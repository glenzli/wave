//! Bounded editable context. Providers can propose operations, never write audio.
use crate::{
    rhythm_cue::MusicGrid,
    timeline_plan::{self, Plan, Replacement},
};
use echo_domain::{MAX_VOLUME_AUTOMATION_CENTIBELS, MIN_VOLUME_AUTOMATION_CENTIBELS};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

mod scene;
pub use scene::SceneTransition;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(tag = "operation", rename_all = "snake_case", deny_unknown_fields)]
pub enum Edit {
    Gain {
        value: i32,
    },
    LowCut {
        value: i32,
    },
    Fades {
        fade_in_ms: u64,
        fade_out_ms: u64,
    },
    Trim {
        start_ms: u64,
        end_ms: u64,
    },
    Hide {
        start_ms: u64,
        end_ms: u64,
    },
    Mute {
        start_ms: u64,
        end_ms: u64,
    },
    Restore {
        start_ms: u64,
        end_ms: u64,
    },
    SegmentGain {
        start_ms: u64,
        end_ms: u64,
        value: i32,
    },
    EqualizerBand {
        index: u32,
        enabled: bool,
        filter_kind: u32,
        frequency_hz: u32,
        q_hundredths: u32,
        value: i32,
    },
    Compressor {
        threshold: i32,
        ratio_tenths: u32,
        attack_ms: u32,
        release_ms: u32,
        makeup: i32,
    },
    Declick {
        repair_percent: u32,
    },
    Deesser {
        frequency_hz: u32,
        threshold: i32,
        value: i32,
    },
    NoiseReduction {
        value: i32,
    },
    Dehum {
        hz: u32,
    },
    Limiter {
        value: i32,
    },
    TrackGain {
        track_id: String,
        value: i32,
    },
    TrackVolumePoint {
        track_id: String,
        start_ms: u64,
        value: i32,
    },
    TrackPan {
        track_id: String,
        value: i32,
    },
    TrackMute {
        track_id: String,
        enabled: bool,
    },
    ClipGain {
        clip_id: String,
        value: i32,
    },
    DialogueRepair {
        clip_id: String,
        plan: Plan,
    },
    RoughCut {
        first_id: String,
        last_id: String,
        start_ms: u64,
        end_ms: u64,
        reason: String,
    },
    MusicCut {
        target_ms: u64,
        cuts: Vec<MusicRemoval>,
        keep_bars: Vec<u32>,
        reason: String,
    },
    SceneTransition {
        plan: SceneTransition,
    },
    ClipPan {
        clip_id: String,
        value: i32,
    },
    ClipMute {
        clip_id: String,
        enabled: bool,
    },
    ClipFades {
        clip_id: String,
        fade_in_ms: u64,
        fade_out_ms: u64,
    },
    MoveClip {
        clip_id: String,
        start_ms: u64,
    },
}

#[derive(Debug, Clone, Copy, Deserialize, PartialEq, Eq, Serialize)]
#[serde(deny_unknown_fields)]
pub struct MusicBars {
    first_bar: u32,
    last_bar: u32,
}

#[derive(Debug, Clone, Copy, Deserialize, PartialEq, Eq, Serialize)]
#[serde(deny_unknown_fields)]
pub struct MusicRemoval {
    bars: MusicBars,
    start_ms: u64,
    end_ms: u64,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct MusicCutInput {
    target_ms: u64,
    cuts: Vec<MusicBars>,
    keep_bars: Vec<u32>,
    reason: String,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum Action {
    Transcribe,
    NoiseProfile,
    VoxDubbing,
    RhythmCue,
    AnalyzeOutput,
    NeuralDenoise,
    SpeechRestore,
    SeparateVocals,
    GenerateNarration,
    GenerateSound,
    GenerateMusic,
    Export,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Proposal {
    pub base: String,
    pub mode: String,
    pub scope: String,
    pub edits: Vec<Edit>,
    pub action: Option<Action>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub action_text: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub duration_seconds: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub timeline_plan: Option<Plan>,
}

impl Proposal {
    pub fn is_music_cut(&self) -> bool {
        matches!(self.edits.as_slice(), [Edit::MusicCut { .. }])
    }

    pub fn reviewed_rough_cut_targets(&self) -> Option<std::collections::BTreeSet<Range>> {
        if self.mode != "multitrack"
            || self.action.is_some()
            || self.timeline_plan.is_some()
            || self.edits.is_empty()
        {
            return None;
        }
        if let [Edit::MusicCut { cuts, .. }] = self.edits.as_slice() {
            return Some(
                cuts.iter()
                    .map(|cut| Range {
                        start_ms: cut.start_ms,
                        end_ms: cut.end_ms,
                    })
                    .collect(),
            );
        }
        self.edits
            .iter()
            .map(|edit| match edit {
                Edit::RoughCut {
                    start_ms, end_ms, ..
                } => Some(Range {
                    start_ms: *start_ms,
                    end_ms: *end_ms,
                }),
                _ => None,
            })
            .collect()
    }

    pub fn reviewed_dialogue_targets(
        &self,
    ) -> Option<std::collections::BTreeSet<crate::timeline_plan::DialogueRange>> {
        if self.edits.is_empty() {
            return None;
        }
        self.edits
            .iter()
            .map(|edit| match edit {
                Edit::DialogueRepair { clip_id, plan } => {
                    Some(crate::timeline_plan::DialogueRange {
                        clip_id: clip_id.clone(),
                        start_ms: plan.start_ms,
                        end_ms: plan.end_ms,
                    })
                }
                _ => None,
            })
            .collect()
    }

    pub fn reviewed_clip_targets(&self) -> Option<std::collections::BTreeSet<&str>> {
        if self.mode != "multitrack" || self.action.is_some() || self.timeline_plan.is_some() {
            return None;
        }
        if let Some(targets) = self
            .edits
            .iter()
            .map(|edit| match edit {
                Edit::DialogueRepair { clip_id, .. } => Some(clip_id.as_str()),
                _ => None,
            })
            .collect::<Option<std::collections::BTreeSet<_>>>()
            .filter(|targets| !targets.is_empty())
        {
            return Some(targets);
        }
        let clips = self
            .edits
            .iter()
            .map(|edit| match edit {
                Edit::ClipGain { clip_id, .. } => Some(clip_id.as_str()),
                _ => None,
            })
            .collect::<Option<std::collections::BTreeSet<_>>>()?;
        (clips.len() >= 2).then_some(clips)
    }
}

const DIALOGUE_TOOL: &str = "wave_stage_dialogue_repair";
const ROUGH_CUT_TOOL: &str = "wave_stage_rough_cut";
const MUSIC_CUT_TOOL: &str = "wave_stage_music_cut";

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Context {
    pub mode: String,
    pub base: String,
    pub scope: String,
    pub duration_ms: u64,
    pub selection: Option<Range>,
    #[serde(default)]
    pub selected_tracks: Vec<String>,
    #[serde(default)]
    pub selected_clips: Vec<String>,
    pub state: Value,
    #[serde(default)]
    pub transcript: Vec<Value>,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq, PartialOrd, Ord)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Range {
    pub start_ms: u64,
    pub end_ms: u64,
}

#[derive(Debug)]
pub struct Draft {
    context: Context,
    edits: Vec<Edit>,
    action: Option<Action>,
    action_text: Option<String>,
    duration_seconds: Option<u32>,
    timeline_plan: Option<Plan>,
}

fn spec(name: &str, description: &str, properties: Value, required: &[&str]) -> Value {
    json!({"type":"function","name":name,"description":description,"inputSchema":{"type":"object","properties":properties,"required":required,"additionalProperties":false}})
}

pub fn tools() -> Vec<Value> {
    let mut tools = vec![
        spec(
            "wave_inspect_draft",
            "Inspect current selected audio, saved controls, original-time evidence and staged edits. No files or inference are accessed.",
            json!({}),
            &[],
        ),
        spec(
            "wave_stage_edit",
            "Stage one operation. Waveform: gain, low_cut (Hz or 0), fades, trim, hide/mute/restore/segment_gain (original ms), noise_reduction, dehum (50 or 60 Hz), limiter, equalizer_band (index 0–5, filter_kind 0–3, frequency_hz, q_hundredths, value, enabled), compressor (threshold, ratio_tenths, attack_ms, release_ms, makeup), declick (repair_percent), deesser (frequency_hz, threshold, value). All gains, levels and thresholds are integer centibels. Multitrack: track_gain/pan/mute by exact track_id; clip_gain/pan/mute/fades/move_clip by exact clip_id. For dialogue leveling across several clips, stage only clip_gain operations in the batch so each clip can be auditioned and accepted separately. In Project scope, track_volume_point uses track_id, start_ms (project time), and value (fader offset, -9600 to 1200). It enables the lane and sets a keyframe. Points interpolate in dB and hold their end values, so use boundary points to keep a duck local. Stage volume points separately from other edits. In Selection scope with a multitrack time range, use wave_stage_timeline_edit for interval edits. Supply only arguments for the selected operation. All edits are reviewed. Selection-scoped waveform edits allow hide/mute/restore/segment_gain only.",
            json!({
                "operation":{"type":"string","enum":["gain","low_cut","fades","trim","hide","mute","restore","segment_gain","equalizer_band","compressor","declick","deesser","noise_reduction","dehum","limiter","track_gain","track_volume_point","track_pan","track_mute","clip_gain","clip_pan","clip_mute","clip_fades","move_clip"]},
                "value":{"type":"integer"},"start_ms":{"type":"integer","minimum":0},"end_ms":{"type":"integer","minimum":0},"fade_in_ms":{"type":"integer","minimum":0},"fade_out_ms":{"type":"integer","minimum":0},"hz":{"type":"integer"},"track_id":{"type":"string"},"clip_id":{"type":"string"},"enabled":{"type":"boolean"},"index":{"type":"integer"},"filter_kind":{"type":"integer"},"frequency_hz":{"type":"integer"},"q_hundredths":{"type":"integer"},"threshold":{"type":"integer"},"ratio_tenths":{"type":"integer"},"attack_ms":{"type":"integer"},"release_ms":{"type":"integer"},"makeup":{"type":"integer"},"repair_percent":{"type":"integer"}
            }),
            &["operation"],
        ),
        spec(
            DIALOGUE_TOOL,
            "Stage one interval repair on an exact selected dialogue clip using project time in milliseconds. Inspect state.dialogueMeasurements first when available. Compare the quiet and active levels against neighboring windows. Use local gain for a level jump and denoise for persistent excess noise. Keep clean speech unchanged. You can stage several nonoverlapping intervals on the same clip or on separate clips in one repair batch. If gain and denoise are justified for the same interval, stage them together once. Each interval is selectable and auditioned in the full mix. State the evidence and any uncertainty.",
            json!({
                "clip_id":{"type":"string"},
                "start_ms":{"type":"integer","minimum":0},
                "end_ms":{"type":"integer","minimum":1},
                "operations":{"type":"array","minItems":1,"maxItems":2,"items":{"oneOf":[
                    {"type":"object","properties":{"operation":{"const":"denoise","type":"string"}},"required":["operation"],"additionalProperties":false},
                    {"type":"object","properties":{"operation":{"const":"gain","type":"string"},"delta_centibels":{"type":"integer","minimum":-3600,"maximum":3600}},"required":["operation","delta_centibels"],"additionalProperties":false}
                ]}}
            }),
            &["clip_id", "start_ms", "end_ms", "operations"],
        ),
        spec(
            "wave_prepare_action",
            "Offer an explicit native action after review. Transcribe source or range (up to five minutes), capture selected noise profile, analyze adjusted output loudness, or open an export dialog. For a multitrack handoff, use vox_dubbing with optional words to speak, or rhythm_cue with a text brief for an original score and separate stems. Wave proposes the current selection or full project as the timing range, and the user can adjust it and include a local timing mix. Vox project scope defaults to overlay from zero, and clip scope can replace the selected dialogue. For one selected source or clip (up to 60 seconds), propose neural_denoise, speech_restore, or separate_vocals. Generate narration (text), a sound effect or a short music background (text and duration_seconds, 1–30 seconds) using the local Infer Runtime. Text is at most 500 characters for direct generation and 4000 for a handoff. Stage an action separately from edit operations. Nothing runs until the user confirms.",
            json!({"action":{"type":"string","enum":["transcribe","noise_profile","analyze_output","neural_denoise","speech_restore","separate_vocals","vox_dubbing","rhythm_cue","generate_narration","generate_sound","generate_music","export"]},"text":{"type":"string"},"duration_seconds":{"type":"integer","minimum":1,"maximum":30}}),
            &["action"],
        ),
    ];
    tools.push(spec(
        timeline_plan::TOOL,
        timeline_plan::DESCRIPTION,
        timeline_plan::properties(),
        &["start_ms", "end_ms", "operations"],
    ));
    tools.push(spec(
        ROUGH_CUT_TOOL,
        "Propose one all-track ripple removal in Project scope. Read timed transcript passages or state.roughCutSections first. Supply the ID of the first whole passage or named music section to remove and the ID of the last; use the same ID for one. Explain the reason. Keep each speaker's distinct points and the music's required sections. Separate proposals are auditioned and selected individually. Never guess a timestamp or a missing passage.",
        json!({"first_id":{"type":"string"},"last_id":{"type":"string"},"reason":{"type":"string","maxLength":300}}),
        &["first_id", "last_id", "reason"],
    ));
    tools.push(spec(
        MUSIC_CUT_TOOL,
        "Stage an exact-duration re-cut of an aligned Rhythm score in Music re-cut scope. Read state.musicCutGrid and state.roughCutSections first. Use absolute, one-based Rhythm bar numbers. Each first_bar and last_bar is inclusive. Choose whole bars to remove from all stems. Combine neighboring removals and keep the final bar. Put every bar containing a required downbeat or ending in keep_bars. The edits must produce exactly target_ms. Use the musical sections to choose joins and explain why they work. Stage one version per turn.",
        json!({
            "target_ms":{"type":"integer","minimum":1},
            "cuts":{"type":"array","minItems":1,"maxItems":24,"items":{
                "type":"object","properties":{"first_bar":{"type":"integer","minimum":1},"last_bar":{"type":"integer","minimum":1}},
                "required":["first_bar","last_bar"],"additionalProperties":false}},
            "keep_bars":{"type":"array","items":{"type":"integer","minimum":1},"uniqueItems":true},
            "reason":{"type":"string","minLength":1,"maxLength":300}
        }),
        &["target_ms", "cuts", "keep_bars", "reason"],
    ));
    tools.push(spec(
        scene::TOOL,
        scene::DESCRIPTION,
        scene::properties(),
        scene::REQUIRED,
    ));
    tools
}

pub fn known_tool(name: &str) -> bool {
    matches!(
        name,
        "wave_inspect_draft"
            | "wave_stage_edit"
            | "wave_prepare_action"
            | timeline_plan::TOOL
            | DIALOGUE_TOOL
            | ROUGH_CUT_TOOL
            | MUSIC_CUT_TOOL
            | scene::TOOL
    )
}
fn invalid() -> String {
    "invalid_editor_operation".into()
}
fn integer(value: &Value, key: &str) -> Result<u64, String> {
    value[key].as_u64().ok_or_else(invalid)
}
fn between(value: i32, min: i32, max: i32) -> Result<(), String> {
    if (min..=max).contains(&value) {
        Ok(())
    } else {
        Err(invalid())
    }
}

impl Draft {
    pub fn new(context: Context) -> Result<Self, String> {
        if !matches!(context.mode.as_str(), "waveform" | "multitrack" | "empty")
            || !matches!(context.scope.as_str(), "selection" | "project" | "music")
            || (context.scope == "music"
                && (context.mode != "multitrack"
                    || context.selection.is_some()
                    || !context.selected_tracks.is_empty()
                    || !context.selected_clips.is_empty()
                    || !context.transcript.is_empty()))
            || (context.mode != "empty" && context.duration_ms == 0)
            || (context.mode == "empty"
                && (context.duration_ms != 0
                    || context.scope != "project"
                    || context.selection.is_some()))
            || context.duration_ms > 86_400_000
            || !context.state.is_object()
            || context.base.len() > 128
            || context.base.is_empty()
            || context.transcript.len() > 512
            || context.selected_tracks.len() > echo_domain::MAX_ASSEMBLY_TRACKS
            || context.selected_clips.len() > 256
        {
            return Err(invalid());
        }
        if let Some(selection) = context.selection
            && (selection.start_ms >= selection.end_ms || selection.end_ms > context.duration_ms)
        {
            return Err(invalid());
        }
        if context.scope == "selection" && context.mode == "waveform" && context.selection.is_none()
        {
            return Err(invalid());
        }
        Ok(Self {
            context,
            edits: Vec::new(),
            action: None,
            action_text: None,
            duration_seconds: None,
            timeline_plan: None,
        })
    }

    pub fn inspect(&self) -> Value {
        // The host supplies only a media-free editing projection. The base is
        // held privately to fence later application, without surfacing it to AI.
        json!({"mode":self.context.mode,"scope":self.context.scope,"duration_ms":self.context.duration_ms,"selection":self.context.selection,"selected_tracks":self.context.selected_tracks,"selected_clips":self.context.selected_clips,"state":self.context.state,"transcript":self.context.transcript,"staged_edits":self.edits,"prepared_action":self.action,"action_text":self.action_text,"duration_seconds":self.duration_seconds,"timeline_plan":self.timeline_plan})
    }

    pub fn proposal(&self) -> Option<Proposal> {
        if self.edits.is_empty() && self.action.is_none() && self.timeline_plan.is_none() {
            return None;
        }
        Some(Proposal {
            base: self.context.base.clone(),
            mode: self.context.mode.clone(),
            scope: self.context.scope.clone(),
            edits: self.edits.clone(),
            action: self.action,
            action_text: self.action_text.clone(),
            duration_seconds: self.duration_seconds,
            timeline_plan: self.timeline_plan.clone(),
        })
    }

    fn stage_rough_cut(
        &mut self,
        first_id: &str,
        last_id: &str,
        reason: &str,
        expected: Option<(u64, u64)>,
    ) -> Result<Value, String> {
        let reason = reason.trim();
        if self.context.mode != "multitrack"
            || self.context.scope != "project"
            || self.action.is_some()
            || self.timeline_plan.is_some()
            || self.edits.len() >= 24
            || reason.is_empty()
            || reason.chars().count() > 300
        {
            return Err(invalid());
        }
        let bounds = |item: &Value| {
            let start = item["startMs"].as_u64()?;
            let end = item["endMs"].as_u64()?;
            (start < end && end <= self.context.duration_ms).then_some((start, end))
        };
        let endpoints = |items: &[Value]| {
            let first = items
                .iter()
                .find(|item| item["id"].as_str() == Some(first_id))?;
            let last = items
                .iter()
                .find(|item| item["id"].as_str() == Some(last_id))?;
            Some((bounds(first)?, bounds(last)?))
        };
        let transcript = &self.context.transcript;
        let speech = endpoints(transcript);
        let ((first_start, first_end), (last_start, last_end)) = speech
            .or_else(|| endpoints(self.context.state["roughCutSections"].as_array()?))
            .ok_or("rough_cut_evidence_not_found")?;
        if first_start > last_start || first_end > last_end {
            return Err("rough_cut_evidence_out_of_order".into());
        }
        let mut start_ms = first_start;
        let mut end_ms = last_end;
        for (start, end) in transcript.iter().filter_map(bounds) {
            if start < end_ms && end > start_ms && (start < start_ms || end > end_ms) {
                return Err("rough_cut_splits_a_spoken_passage".into());
            }
        }
        if speech.is_some() {
            // Retain a short margin for imperfect speech timing, without cutting
            // neighboring passages. Music markers keep their exact boundaries.
            start_ms = transcript
                .iter()
                .filter_map(bounds)
                .map(|(_, end)| end)
                .filter(|end| *end <= start_ms)
                .fold(start_ms.saturating_sub(120), u64::max);
            end_ms = transcript
                .iter()
                .filter_map(bounds)
                .map(|(start, _)| start)
                .filter(|start| *start >= end_ms)
                .fold((end_ms + 120).min(self.context.duration_ms), u64::min);
        }
        if start_ms == 0 && end_ms == self.context.duration_ms {
            return Err(invalid());
        }
        if expected.is_some_and(|bounds| bounds != (start_ms, end_ms)) {
            return Err("rough_cut_evidence_changed".into());
        }
        for edit in &self.edits {
            let Edit::RoughCut {
                start_ms: start,
                end_ms: end,
                ..
            } = edit
            else {
                return Err(invalid());
            };
            if *start < end_ms && *end > start_ms {
                return Err("rough_cut_overlaps_an_existing_proposal".into());
            }
        }
        self.edits.push(Edit::RoughCut {
            first_id: first_id.to_owned(),
            last_id: last_id.to_owned(),
            start_ms,
            end_ms,
            reason: reason.to_owned(),
        });
        Ok(
            json!({"staged": true, "start_ms": start_ms, "end_ms": end_ms, "requires_wave_review": true}),
        )
    }

    fn stage_music_cut(&mut self, mut input: MusicCutInput) -> Result<Value, String> {
        let reason = input.reason.trim();
        if self.context.mode != "multitrack"
            || self.context.scope != "music"
            || self.action.is_some()
            || self.timeline_plan.is_some()
            || !self.edits.is_empty()
            || input.cuts.is_empty()
            || input.cuts.len() > 24
            || reason.is_empty()
            || reason.chars().count() > 300
            || input.target_ms == 0
            || input.target_ms >= self.context.duration_ms
        {
            return Err(invalid());
        }
        let grid: MusicGrid = serde_json::from_value(self.context.state["musicCutGrid"].clone())
            .map_err(|_| "music_cut_needs_aligned_rhythm_stems")?;
        let end_bar = grid.end_bar().ok_or_else(invalid)?;
        if grid.boundary(end_bar) != Some(self.context.duration_ms) {
            return Err("music_cut_needs_aligned_rhythm_stems".into());
        }
        input.keep_bars.sort_unstable();
        if input.keep_bars.windows(2).any(|bars| bars[0] == bars[1])
            || input
                .keep_bars
                .iter()
                .any(|bar| *bar < grid.first_bar || *bar >= end_bar)
        {
            return Err("music_cut_unknown_protected_bar".into());
        }
        input.cuts.sort_unstable_by_key(|cut| cut.first_bar);
        let mut cuts = Vec::new();
        let mut removed = 0;
        for bars in input.cuts {
            if bars.first_bar > bars.last_bar || bars.last_bar >= end_bar - 1 {
                return Err("music_cut_must_preserve_the_final_bar".into());
            }
            let start_ms = grid
                .boundary(bars.first_bar)
                .ok_or("music_cut_unknown_bar")?;
            let end_ms = grid
                .boundary(bars.last_bar + 1)
                .ok_or("music_cut_unknown_bar")?;
            if cuts
                .last()
                .is_some_and(|cut: &MusicRemoval| cut.end_ms >= start_ms)
            {
                return Err("music_cut_merge_overlapping_or_adjacent_bars".into());
            }
            if input
                .keep_bars
                .iter()
                .any(|bar| (bars.first_bar..=bars.last_bar).contains(bar))
            {
                return Err("music_cut_removes_a_protected_bar".into());
            }
            removed += end_ms - start_ms;
            cuts.push(MusicRemoval {
                bars,
                start_ms,
                end_ms,
            });
        }
        let duration = self.context.duration_ms - removed;
        if duration != input.target_ms {
            return Ok(
                json!({"staged": false, "reason": "music_cut_duration_mismatch",
                "result_ms": duration, "requested_ms": input.target_ms}),
            );
        }
        self.edits.push(Edit::MusicCut {
            target_ms: input.target_ms,
            cuts,
            keep_bars: input.keep_bars,
            reason: reason.to_owned(),
        });
        Ok(
            json!({"staged": true, "duration_ms": duration, "edit": self.edits[0], "requires_wave_review": true}),
        )
    }

    fn stage_scene(&mut self, plan: SceneTransition) -> Result<Value, String> {
        if !self.edits.is_empty() || self.action.is_some() || self.timeline_plan.is_some() {
            return Err(invalid());
        }
        plan.validate(&self.context)?;
        self.edits.push(Edit::SceneTransition { plan });
        Ok(json!({"staged":true,"edit":self.edits[0],"requires_wave_review":true}))
    }

    pub fn execute(&mut self, tool: &str, args: Value) -> Result<Value, String> {
        if self.context.scope == "music"
            && !matches!(
                tool,
                "wave_inspect_draft" | MUSIC_CUT_TOOL | "wave_stage_edit"
            )
        {
            return Err(invalid());
        }
        match tool {
            "wave_inspect_draft" if args.as_object().is_some_and(serde_json::Map::is_empty) => {
                Ok(self.inspect())
            }
            MUSIC_CUT_TOOL => {
                self.stage_music_cut(serde_json::from_value(args).map_err(|_| invalid())?)
            }
            scene::TOOL => self.stage_scene(serde_json::from_value(args).map_err(|_| invalid())?),
            ROUGH_CUT_TOOL => {
                #[derive(Deserialize)]
                #[serde(deny_unknown_fields)]
                struct Arguments {
                    first_id: String,
                    last_id: String,
                    reason: String,
                }
                let args: Arguments = serde_json::from_value(args).map_err(|_| invalid())?;
                self.stage_rough_cut(&args.first_id, &args.last_id, &args.reason, None)
            }
            "wave_stage_edit" | DIALOGUE_TOOL => {
                let edit = if tool == DIALOGUE_TOOL {
                    let mut arguments = args.as_object().cloned().ok_or_else(invalid)?;
                    let clip_id = arguments
                        .remove("clip_id")
                        .and_then(|id| id.as_str().map(str::to_owned))
                        .ok_or_else(invalid)?;
                    let plan =
                        serde_json::from_value(Value::Object(arguments)).map_err(|_| invalid())?;
                    Edit::DialogueRepair { clip_id, plan }
                } else {
                    serde_json::from_value(args).map_err(|_| invalid())?
                };
                if let Edit::SceneTransition { plan } = edit {
                    return self.stage_scene(plan);
                }
                if let Edit::MusicCut {
                    target_ms,
                    cuts,
                    keep_bars,
                    reason,
                } = edit
                {
                    return self.stage_music_cut(MusicCutInput {
                        target_ms,
                        cuts: cuts.into_iter().map(|cut| cut.bars).collect(),
                        keep_bars,
                        reason,
                    });
                }
                if self.context.scope == "music" {
                    return Err(invalid());
                }
                if let Edit::RoughCut {
                    first_id,
                    last_id,
                    start_ms,
                    end_ms,
                    reason,
                } = &edit
                {
                    return self.stage_rough_cut(
                        first_id,
                        last_id,
                        reason,
                        Some((*start_ms, *end_ms)),
                    );
                }
                self.validate_edit(&edit)?;
                if self.edits.len() >= 24 || self.action.is_some() || self.timeline_plan.is_some() {
                    return Err(invalid());
                }
                let volume_point = matches!(edit, Edit::TrackVolumePoint { .. });
                let dialogue = matches!(edit, Edit::DialogueRepair { .. });
                if self.edits.iter().any(|other| {
                    matches!(
                        other,
                        Edit::RoughCut { .. } | Edit::MusicCut { .. } | Edit::SceneTransition { .. }
                    )
                        || matches!(other, Edit::TrackVolumePoint { .. }) != volume_point
                        || matches!(other, Edit::DialogueRepair { .. }) != dialogue
                        || matches!(
                            (&edit, other),
                            (Edit::DialogueRepair { clip_id, plan }, Edit::DialogueRepair { clip_id: other_id, plan: other_plan })
                                if clip_id == other_id && plan.overlaps(other_plan)
                        )
                        || matches!(
                            (&edit, other),
                            (
                                Edit::TrackVolumePoint { track_id, start_ms, .. },
                                Edit::TrackVolumePoint { track_id: other_track, start_ms: other_time, .. }
                            ) if track_id == other_track && start_ms == other_time
                        )
                }) {
                    return Err(invalid());
                }
                self.edits.push(edit);
                Ok(json!({"staged":true,"edits":self.edits}))
            }
            timeline_plan::TOOL => {
                if self.timeline_plan.is_some()
                    || self.action.is_some()
                    || !self.edits.is_empty()
                    || self.context.mode != "multitrack"
                {
                    return Err(invalid());
                }
                let plan: Plan = serde_json::from_value(args).map_err(|_| invalid())?;
                let compiled = plan.compile().map_err(str::to_owned)?;
                let selected = self.selected_timeline_range()?;
                if plan.start_ms < selected.start_ms || plan.end_ms > selected.end_ms {
                    return Err(invalid());
                }
                if let Some(Replacement::Material(id)) = compiled.replacement {
                    let id = id.to_string();
                    if !self.context.state["projectMaterials"]
                        .as_array()
                        .is_some_and(|materials| {
                            materials
                                .iter()
                                .any(|asset| asset["id"].as_str() == Some(id.as_str()))
                        })
                    {
                        return Err(invalid());
                    }
                }
                if let Some(id) = compiled.placement.and_then(|place| place.track_id) {
                    let id = id.to_string();
                    if !self.context.state["tracks"]
                        .as_array()
                        .is_some_and(|tracks| {
                            tracks
                                .iter()
                                .any(|track| track["id"].as_str() == Some(id.as_str()))
                        })
                    {
                        return Err(invalid());
                    }
                }
                self.timeline_plan = Some(plan);
                Ok(
                    json!({"status":"staged","timeline_plan":self.timeline_plan,"requires_wave_review":true}),
                )
            }
            "wave_prepare_action" => {
                #[derive(Deserialize)]
                #[serde(deny_unknown_fields)]
                struct Argument {
                    action: Action,
                    text: Option<String>,
                    duration_seconds: Option<u32>,
                }
                let arg: Argument = serde_json::from_value(args).map_err(|_| invalid())?;
                if self.action.is_some() || !self.edits.is_empty() || self.timeline_plan.is_some() {
                    return Err(invalid());
                }
                self.validate_action(arg.action)?;
                let text = arg.text.map(|value| value.trim().to_owned());
                let is_generation = matches!(
                    arg.action,
                    Action::GenerateNarration | Action::GenerateSound | Action::GenerateMusic
                );
                let is_sound = matches!(arg.action, Action::GenerateSound | Action::GenerateMusic);
                let accepts_text =
                    is_generation || matches!(arg.action, Action::VoxDubbing | Action::RhythmCue);
                match &text {
                    Some(value)
                        if value.is_empty()
                            || value.chars().count() > if is_generation { 500 } else { 4000 }
                            || !accepts_text =>
                    {
                        return Err(invalid());
                    }
                    None if is_generation || arg.action == Action::RhythmCue => {
                        return Err(invalid());
                    }
                    _ => {}
                }
                if is_sound != arg.duration_seconds.is_some()
                    || arg.duration_seconds.is_some_and(|n| !(1..=30).contains(&n))
                {
                    return Err(invalid());
                }
                self.action = Some(arg.action);
                self.action_text = text;
                self.duration_seconds = arg.duration_seconds;
                Ok(
                    json!({"prepared":arg.action,"text":self.action_text,"duration_seconds":self.duration_seconds,"requires_user_confirmation":true}),
                )
            }
            _ => Err(invalid()),
        }
    }

    fn range(&self, start: u64, end: u64, selection_scoped: bool) -> Result<(), String> {
        let trim_start = integer(&self.context.state, "trimStartMillis")?;
        let trim_end = integer(&self.context.state, "trimEndMillis")?;
        if start < trim_start || end > trim_end || start >= end {
            return Err(invalid());
        }
        if selection_scoped && self.context.scope == "selection" {
            let selection = self.context.selection.ok_or_else(invalid)?;
            if start < selection.start_ms || end > selection.end_ms {
                return Err(invalid());
            }
        }
        Ok(())
    }

    fn track(&self, id: &str) -> Result<&Value, String> {
        if self.context.scope == "selection"
            && !self.context.selected_tracks.iter().any(|v| v == id)
        {
            return Err(invalid());
        }
        self.context.state["tracks"]
            .as_array()
            .and_then(|v| v.iter().find(|t| t["id"] == id))
            .ok_or_else(invalid)
    }
    fn clip(&self, id: &str) -> Result<&Value, String> {
        if self.context.scope == "selection" && !self.context.selected_clips.iter().any(|v| v == id)
        {
            return Err(invalid());
        }
        self.context.state["tracks"]
            .as_array()
            .into_iter()
            .flatten()
            .flat_map(|t| t["clips"].as_array().into_iter().flatten())
            .find(|c| c["id"] == id)
            .ok_or_else(invalid)
    }

    fn validate_edit(&self, edit: &Edit) -> Result<(), String> {
        use Edit::*;
        if self.context.mode == "empty" {
            return Err(invalid());
        }
        if self.context.mode == "waveform" {
            match edit {
                Hide { start_ms, end_ms }
                | Mute { start_ms, end_ms }
                | Restore { start_ms, end_ms } => self.range(*start_ms, *end_ms, true),
                SegmentGain {
                    start_ms,
                    end_ms,
                    value,
                } => {
                    self.range(*start_ms, *end_ms, true)?;
                    between(*value, -2400, 1200)
                }
                _ if self.context.scope == "selection" => Err(invalid()),
                EqualizerBand {
                    index,
                    filter_kind,
                    frequency_hz,
                    q_hundredths,
                    value,
                    ..
                } if *index < 6
                    && *filter_kind <= 3
                    && (20..=20000).contains(frequency_hz)
                    && (10..=2000).contains(q_hundredths) =>
                {
                    between(*value, -1200, 1200)
                }
                Compressor {
                    threshold,
                    ratio_tenths,
                    attack_ms,
                    release_ms,
                    makeup,
                } if (10..=200).contains(ratio_tenths)
                    && (1..=200).contains(attack_ms)
                    && (20..=2000).contains(release_ms) =>
                {
                    between(*threshold, -6000, 0)?;
                    between(*makeup, 0, 2400)
                }
                Declick { repair_percent } if *repair_percent <= 100 => Ok(()),
                Deesser {
                    frequency_hz,
                    threshold,
                    value,
                } if (3000..=12000).contains(frequency_hz) => {
                    between(*threshold, -6000, 0)?;
                    between(*value, 0, 1800)
                }
                Gain { value } => between(*value, -2400, 1200),
                LowCut { value } if *value == 0 => Ok(()),
                LowCut { value } => between(*value, 20, 240),
                NoiseReduction { value } => between(*value, 0, 2400),
                Limiter { value } => between(*value, -600, 0),
                Dehum { hz } if [50, 60].contains(hz) => Ok(()),
                Fades {
                    fade_in_ms,
                    fade_out_ms,
                } => {
                    let trim = integer(&self.context.state, "trimEndMillis")?
                        .saturating_sub(integer(&self.context.state, "trimStartMillis")?);
                    if fade_in_ms.saturating_add(*fade_out_ms) <= trim {
                        Ok(())
                    } else {
                        Err(invalid())
                    }
                }
                Trim { start_ms, end_ms }
                    if end_ms.saturating_sub(*start_ms) >= 50
                        && *end_ms <= self.context.duration_ms =>
                {
                    Ok(())
                }
                _ => Err(invalid()),
            }
        } else {
            if let DialogueRepair { clip_id, plan } = edit {
                let compiled = plan.compile().map_err(str::to_owned)?;
                let clip = self.clip(clip_id)?;
                let start = integer(clip, "timelineStartMillis")?;
                let end = start.saturating_add(
                    integer(clip, "sourceEndMillis")?
                        .saturating_sub(integer(clip, "sourceStartMillis")?),
                );
                if self.context.scope != "selection"
                    || !self.context.selected_clips.iter().any(|id| id == clip_id)
                    || compiled.trim
                    || compiled.sound.is_some()
                    || !compiled.edits_selection()
                    || plan.start_ms < start
                    || plan.end_ms > end.min(self.context.duration_ms)
                    || plan.end_ms - plan.start_ms > 60_000
                    || self.context.selection.is_some_and(|selection| {
                        plan.start_ms < selection.start_ms || plan.end_ms > selection.end_ms
                    })
                {
                    return Err(invalid());
                }
                return Ok(());
            }
            if self.context.scope == "selection" && self.context.state["timeSelection"].is_object()
            {
                return Err(invalid());
            }
            match edit {
                TrackGain { track_id, value } => {
                    self.track(track_id)?;
                    between(*value, -2400, 1200)
                }
                TrackVolumePoint {
                    track_id,
                    start_ms,
                    value,
                } if self.context.scope == "project" && *start_ms <= self.context.duration_ms => {
                    self.track(track_id)?;
                    between(
                        *value,
                        i32::from(MIN_VOLUME_AUTOMATION_CENTIBELS),
                        i32::from(MAX_VOLUME_AUTOMATION_CENTIBELS),
                    )
                }
                TrackPan { track_id, value } => {
                    self.track(track_id)?;
                    between(*value, -100, 100)
                }
                TrackMute { track_id, .. } => {
                    self.track(track_id)?;
                    Ok(())
                }
                ClipGain { clip_id, value } => {
                    self.clip(clip_id)?;
                    between(*value, -2400, 1200)
                }
                ClipPan { clip_id, value } => {
                    self.clip(clip_id)?;
                    between(*value, -100, 100)
                }
                ClipMute { clip_id, .. } => {
                    self.clip(clip_id)?;
                    Ok(())
                }
                ClipFades {
                    clip_id,
                    fade_in_ms,
                    fade_out_ms,
                } => {
                    let clip = self.clip(clip_id)?;
                    let duration = integer(clip, "sourceEndMillis")?
                        .saturating_sub(integer(clip, "sourceStartMillis")?);
                    if fade_in_ms.saturating_add(*fade_out_ms) <= duration {
                        Ok(())
                    } else {
                        Err(invalid())
                    }
                }
                MoveClip { clip_id, start_ms } => {
                    let clip = self.clip(clip_id)?;
                    let duration = integer(clip, "sourceEndMillis")?
                        .saturating_sub(integer(clip, "sourceStartMillis")?);
                    if start_ms.saturating_add(duration) <= 14_400_000 {
                        Ok(())
                    } else {
                        Err(invalid())
                    }
                }
                _ => Err(invalid()),
            }
        }
    }

    fn selected_timeline_range(&self) -> Result<Range, String> {
        let selected = &self.context.state["timelineSelection"];
        let clip = selected["clip_id"].as_str().ok_or_else(invalid)?;
        if !self.context.selected_clips.iter().any(|id| id == clip) {
            return Err(invalid());
        }
        let start_ms = integer(selected, "start_ms")?;
        let end_ms = integer(selected, "end_ms")?;
        if start_ms >= end_ms || end_ms > self.context.duration_ms {
            return Err(invalid());
        }
        Ok(Range { start_ms, end_ms })
    }

    fn validate_action(&self, action: Action) -> Result<(), String> {
        let editing_pinned_clip = self.context.state["editingPinnedClip"].as_bool() == Some(true);
        match action {
            Action::GenerateNarration | Action::GenerateSound | Action::GenerateMusic => Ok(()),
            Action::Export if self.context.mode != "empty" && !editing_pinned_clip => Ok(()),
            Action::AnalyzeOutput if self.context.mode == "waveform" => Ok(()),
            Action::NeuralDenoise | Action::SpeechRestore | Action::SeparateVocals => {
                let range = match self.context.mode.as_str() {
                    "multitrack" => self.selected_timeline_range()?,
                    "waveform" if !editing_pinned_clip => match self.context.selection {
                        Some(range) => range,
                        None => Range {
                            start_ms: integer(&self.context.state, "trimStartMillis")?,
                            end_ms: integer(&self.context.state, "trimEndMillis")?,
                        },
                    },
                    _ => return Err(invalid()),
                };
                if (1..=60_000).contains(&range.end_ms.saturating_sub(range.start_ms)) {
                    Ok(())
                } else {
                    Err(invalid())
                }
            }
            Action::VoxDubbing | Action::RhythmCue if self.context.mode == "multitrack" => Ok(()),
            Action::Transcribe if self.context.mode == "waveform" => {
                let duration = integer(&self.context.state, "trimEndMillis")?
                    .saturating_sub(integer(&self.context.state, "trimStartMillis")?);
                if self
                    .context
                    .selection
                    .map_or(duration, |r| r.end_ms - r.start_ms)
                    <= 300_000
                {
                    Ok(())
                } else {
                    Err(invalid())
                }
            }
            Action::NoiseProfile
                if self.context.mode == "waveform" && self.context.selection.is_some() =>
            {
                Ok(())
            }
            _ => Err(invalid()),
        }
    }
}

#[cfg(test)]
mod tests;
