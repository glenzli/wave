//! One declarative operation list, shared by connected clients and the native
//! conversation. Audio and project mutation remain with the editor.
use echo_domain::{AssemblyTrackId, MAX_ASSEMBLY_DURATION_MILLIS};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

pub(crate) const TOOL: &str = "wave_stage_timeline_edit";
pub(crate) const DESCRIPTION: &str = "Stage one reviewable batch on the selected timeline clip using composition milliseconds. Compose trim, denoise, gain, generate_sound and place_sound as needed. Trim keeps its requested interval at the same timeline location. Denoise and gain affect the retained interval, or the selected range when there is no trim. Gain is a signed change in centibels (100 = 1 dB). Sound uses OpenAI Sound to create one non-musical effect; place_sound adds it at an explicit timeline time on an existing track by ID or on a new track. Omit placement to keep the generated effect in project materials. Wave reviews all changes together.";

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
    },
    PlaceSound {
        start_ms: u64,
        #[serde(default)]
        track_id: Option<AssemblyTrackId>,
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
                } if compiled.sound.is_none()
                    && (1..=30).contains(duration_seconds)
                    && !prompt.trim().is_empty()
                    && prompt.chars().count() <= 500
                    && !prompt.contains('\0') =>
                {
                    compiled.sound = Some(Sound {
                        prompt: prompt.trim(),
                        duration_seconds: *duration_seconds,
                    });
                }
                Operation::PlaceSound { start_ms, track_id } if compiled.placement.is_none() => {
                    compiled.placement = Some(Placement {
                        start_ms: *start_ms,
                        track_id: *track_id,
                    })
                }
                _ => return Err("invalid_timeline_operation"),
            }
        }
        if compiled.denoise && compiled.end_ms - compiled.start_ms > 60_000 {
            return Err("denoise_selection_exceeds_60_seconds");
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
        operation("generate_sound",json!({"prompt":{"type":"string","minLength":1,"maxLength":500},"duration_seconds":{"type":"integer","minimum":1,"maximum":30}}),&["prompt","duration_seconds"]),
        operation("place_sound",json!({"start_ms":time,"track_id":{"type":"string","format":"uuid"}}),&["start_ms"])
    ]}}})
}

#[cfg(test)]
mod tests;
