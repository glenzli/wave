//! One declarative operation list, shared by connected clients and the native
//! conversation. Audio and project mutation remain with the editor.
use echo_domain::{AssemblyTrackId, AssetId, MAX_ASSEMBLY_DURATION_MILLIS};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

pub(crate) const TOOL: &str = "wave_stage_timeline_edit";
pub(crate) const DESCRIPTION: &str = "Stage a reviewable edit on the selected timeline clip using composition milliseconds. Trim keeps its interval in place. Denoise and gain affect the retained interval or the selected range. Gain is a signed change in centibels (100 = 1 dB). generate_sound uses OpenAI Sound for an original sound effect; set ambience=true for original background sound. place_sound adds it on an existing or new track. replace_sound replaces exactly the plan range in the selected clip. Use replace_sound alone with material_id from state.projectMaterials to use existing audio, or pair it with generate_sound and request enough whole seconds to cover the range. Both use the start of the candidate and keep the timing of the rest of the project. Omit placement and replacement to keep generated sound in project materials. Wave reviews the proposal before applying it.";

#[derive(Clone, Debug, Deserialize, PartialEq, Eq, Serialize)]
#[serde(tag = "operation", rename_all = "snake_case", deny_unknown_fields)]
pub(crate) enum Operation {
    Trim {
        start_ms: u64,
        end_ms: u64,
    },
    Denoise,
    Gain {
        delta_centibels: i16,
    },
    GenerateSound {
        prompt: String,
        duration_seconds: u32,
        #[serde(default, skip_serializing_if = "std::ops::Not::not")]
        ambience: bool,
    },
    PlaceSound {
        start_ms: u64,
        #[serde(default)]
        track_id: Option<AssemblyTrackId>,
    },
    ReplaceSound {
        #[serde(default, skip_serializing_if = "Option::is_none")]
        material_id: Option<AssetId>,
    },
}

#[derive(Clone, Debug, Deserialize, PartialEq, Eq, Serialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Plan {
    pub start_ms: u64,
    pub end_ms: u64,
    pub operations: Vec<Operation>,
}

#[derive(Clone, Debug, Deserialize, Eq, Ord, PartialEq, PartialOrd, Serialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct DialogueRange {
    pub clip_id: String,
    pub start_ms: u64,
    pub end_ms: u64,
}

#[derive(Clone, Copy, Debug, Serialize)]
pub(crate) struct Placement {
    pub start_ms: u64,
    pub track_id: Option<AssemblyTrackId>,
}

#[derive(Debug)]
pub(crate) struct Sound<'a> {
    pub prompt: &'a str,
    pub duration_seconds: u32,
    pub ambience: bool,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub(crate) enum Replacement {
    Generated,
    Material(AssetId),
}

#[derive(Debug)]
pub(crate) struct Compiled<'a> {
    pub start_ms: u64,
    pub end_ms: u64,
    pub trim: bool,
    pub denoise: bool,
    pub gain: Option<i16>,
    pub sound: Option<Sound<'a>>,
    pub placement: Option<Placement>,
    pub replacement: Option<Replacement>,
}

impl Compiled<'_> {
    pub fn edits_selection(&self) -> bool {
        self.trim || self.denoise || self.gain.is_some()
    }
}

impl Plan {
    pub(crate) fn overlaps(&self, other: &Self) -> bool {
        self.start_ms < other.end_ms && other.start_ms < self.end_ms
    }

    pub(crate) fn compile(&self) -> Result<Compiled<'_>, &'static str> {
        if self.start_ms >= self.end_ms
            || self.end_ms > MAX_ASSEMBLY_DURATION_MILLIS
            || !(1..=5).contains(&self.operations.len())
        {
            return Err("invalid_timeline_plan");
        }
        let mut compiled = Compiled {
            start_ms: self.start_ms,
            end_ms: self.end_ms,
            trim: false,
            denoise: false,
            gain: None,
            sound: None,
            placement: None,
            replacement: None,
        };
        for op in &self.operations {
            match op {
                Operation::Trim { start_ms, end_ms }
                    if !compiled.trim
                        && self.start_ms <= *start_ms
                        && start_ms < end_ms
                        && *end_ms <= self.end_ms =>
                {
                    compiled.trim = true;
                    compiled.start_ms = *start_ms;
                    compiled.end_ms = *end_ms;
                }
                Operation::Denoise if !compiled.denoise => compiled.denoise = true,
                Operation::Gain { delta_centibels }
                    if compiled.gain.is_none()
                        && (-3600..=3600).contains(delta_centibels)
                        && *delta_centibels != 0 =>
                {
                    compiled.gain = Some(*delta_centibels)
                }
                Operation::GenerateSound {
                    prompt,
                    duration_seconds,
                    ambience,
                } if compiled.sound.is_none()
                    && (1..=30).contains(duration_seconds)
                    && !prompt.trim().is_empty()
                    && prompt.chars().count() <= 500
                    && !prompt.contains('\0') =>
                {
                    compiled.sound = Some(Sound {
                        prompt: prompt.trim(),
                        duration_seconds: *duration_seconds,
                        ambience: *ambience,
                    });
                }
                Operation::PlaceSound { start_ms, track_id } if compiled.placement.is_none() => {
                    compiled.placement = Some(Placement {
                        start_ms: *start_ms,
                        track_id: *track_id,
                    })
                }
                Operation::ReplaceSound { material_id } if compiled.replacement.is_none() => {
                    compiled.replacement =
                        Some(material_id.map_or(Replacement::Generated, Replacement::Material));
                }
                _ => return Err("invalid_timeline_operation"),
            }
        }
        if compiled.denoise && compiled.end_ms - compiled.start_ms > 60_000 {
            return Err("denoise_selection_exceeds_60_seconds");
        }
        if let Some(replacement) = compiled.replacement {
            if compiled.edits_selection() || compiled.placement.is_some() {
                return Err("replace_sound_requires_its_own_range");
            }
            match (replacement, &compiled.sound) {
                (Replacement::Generated, Some(sound))
                    if compiled.end_ms - compiled.start_ms
                        > u64::from(sound.duration_seconds) * 1000 =>
                {
                    return Err("generated_sound_does_not_cover_replacement_range");
                }
                (Replacement::Generated, None) => return Err("replace_sound_requires_generation"),
                (Replacement::Material(_), Some(_)) => {
                    return Err("choose_one_replacement_sound");
                }
                _ => {}
            }
        }
        if let Some(place) = compiled.placement {
            let sound = compiled
                .sound
                .as_ref()
                .ok_or("place_sound_requires_generation")?;
            if place
                .start_ms
                .checked_add(u64::from(sound.duration_seconds) * 1000)
                .is_none_or(|end| end > MAX_ASSEMBLY_DURATION_MILLIS)
            {
                return Err("sound_placement_exceeds_timeline");
            }
        }
        Ok(compiled)
    }
}

pub(crate) fn properties() -> Value {
    let time = json!({"type":"integer","minimum":0});
    let operation = |name: &str, mut fields: Value, required: &[&str]| {
        fields["operation"] = json!({"const":name, "type":"string"});
        let required: Vec<_> = std::iter::once("operation")
            .chain(required.iter().copied())
            .collect();
        json!({"type":"object","properties":fields,"required":required,"additionalProperties":false})
    };
    json!({"start_ms":time,"end_ms":time,"operations":{"type":"array","minItems":1,"maxItems":5,"items":{"oneOf":[
        operation("trim",json!({"start_ms":time,"end_ms":time}),&["start_ms","end_ms"]),
        operation("denoise",json!({}),&[]),
        operation("gain",json!({"delta_centibels":{"type":"integer","minimum":-3600,"maximum":3600}}),&["delta_centibels"]),
        operation("generate_sound",json!({"prompt":{"type":"string","minLength":1,"maxLength":500},"duration_seconds":{"type":"integer","minimum":1,"maximum":30},"ambience":{"type":"boolean"}}),&["prompt","duration_seconds"]),
        operation("place_sound",json!({"start_ms":time,"track_id":{"type":"string","format":"uuid"}}),&["start_ms"]),
        operation("replace_sound",json!({"material_id":{"type":"string","format":"uuid"}}),&[])
    ]}}})
}

#[cfg(test)]
mod tests;
