//! The conversation contract for one wall-to-room transition.
use super::{Context, invalid};
use echo_domain::{MAX_ASSEMBLY_CLIPS, MAX_ASSEMBLY_TRACKS};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

pub(super) const TOOL: &str = "wave_stage_scene_transition";
pub(super) const DESCRIPTION: &str = "Stage one wall-to-room transition in a multitrack project. Inspect the timeline and use exact clip IDs for a dry dialogue clip and an interior ambience clip, plus an optional hallway ambience clip on a third track. Choose project-time start, door opening, arrival in the room and end from the user's cues. Use negative far_gain_centibels for distance, wall_percent for occlusion, a positive room_tone_gain_centibels to bring up the interior bed, and room_return_centibels/room_decay_ms for the room. Hallway gain is a negative offset. Start at least 160 ms before the door, transition for at least 180 ms, and keep at least 240 ms in the room. All target clips must cover the interval and have no existing clip gain points. Preserve other clips. Stage only one scene and explain your choices. Wave prepares one full-mix A/B; nothing is applied yet.";
pub(super) const REQUIRED: &[&str] = &[
    "dialogue_clip_id",
    "room_tone_clip_id",
    "start_ms",
    "opening_ms",
    "arrival_ms",
    "end_ms",
    "far_gain_centibels",
    "wall_percent",
    "room_tone_gain_centibels",
    "room_return_centibels",
    "room_decay_ms",
    "reason",
];

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct HallTone {
    clip_id: String,
    gain_centibels: i16,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct SceneTransition {
    dialogue_clip_id: String,
    room_tone_clip_id: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    hall_tone: Option<HallTone>,
    start_ms: u64,
    opening_ms: u64,
    arrival_ms: u64,
    end_ms: u64,
    far_gain_centibels: i16,
    wall_percent: u8,
    room_tone_gain_centibels: i16,
    room_return_centibels: i16,
    room_decay_ms: u16,
    reason: String,
}

pub(super) fn properties() -> Value {
    json!({
        "dialogue_clip_id": {"type":"string"},
        "room_tone_clip_id": {"type":"string"},
        "hall_tone": {"type":"object","properties":{
            "clip_id":{"type":"string"},
            "gain_centibels":{"type":"integer","minimum":-2400,"maximum":-100}
        },"required":["clip_id","gain_centibels"],"additionalProperties":false},
        "start_ms": {"type":"integer","minimum":0},
        "opening_ms": {"type":"integer","minimum":160},
        "arrival_ms": {"type":"integer","minimum":340},
        "end_ms": {"type":"integer","minimum":580},
        "far_gain_centibels": {"type":"integer","minimum":-1800,"maximum":-300},
        "wall_percent": {"type":"integer","minimum":35,"maximum":95},
        "room_tone_gain_centibels": {"type":"integer","minimum":100,"maximum":1200},
        "room_return_centibels": {"type":"integer","minimum":-3000,"maximum":-600},
        "room_decay_ms": {"type":"integer","minimum":350,"maximum":3500},
        "reason": {"type":"string","minLength":1,"maxLength":300}
    })
}

impl SceneTransition {
    pub(super) fn validate(&self, context: &Context) -> Result<(), String> {
        if context.mode != "multitrack"
            || !matches!(context.scope.as_str(), "project" | "selection")
            || self.opening_ms.saturating_sub(self.start_ms) < 160
            || self.arrival_ms.saturating_sub(self.opening_ms) < 180
            || self.end_ms.saturating_sub(self.arrival_ms) < 240
            || self.end_ms > context.duration_ms
            || self.end_ms - self.start_ms > 45_000
            || (context.scope == "selection"
                && context.selection.is_none_or(|range| {
                    self.start_ms < range.start_ms || self.end_ms > range.end_ms
                }))
            || !(-1800..=-300).contains(&self.far_gain_centibels)
            || !(35..=95).contains(&self.wall_percent)
            || !(100..=1200).contains(&self.room_tone_gain_centibels)
            || !(-3000..=-600).contains(&self.room_return_centibels)
            || !(350..=3500).contains(&self.room_decay_ms)
            || !(1..=300).contains(&self.reason.trim().chars().count())
        {
            return Err(invalid());
        }

        let tracks = context.state["tracks"].as_array().ok_or_else(invalid)?;
        let clip_count: usize = tracks
            .iter()
            .filter_map(|track| track["clips"].as_array())
            .map(Vec::len)
            .sum();
        if tracks.len() + 2 > MAX_ASSEMBLY_TRACKS
            || clip_count + 2 > MAX_ASSEMBLY_CLIPS
            || tracks.iter().any(|track| track["solo"] == true)
        {
            return Err(invalid());
        }
        let (dialogue_track, dialogue) = self.target(tracks, &self.dialogue_clip_id)?;
        let (room_track, _) = self.target(tracks, &self.room_tone_clip_id)?;
        if dialogue_track["id"] == room_track["id"]
            || !dialogue_track["outputBusId"].is_null()
            || dialogue_track["sends"]
                .as_array()
                .is_some_and(|sends| !sends.is_empty())
            || dialogue_track["inserts"]
                .as_array()
                .is_some_and(|inserts| inserts.iter().any(|insert| insert["enabled"] == true))
            || dialogue_track["volumeAutomation"]["enabled"] == true
        {
            return Err(invalid());
        }
        // The filtered and wet layers reuse a source slice. Keep the original
        // clip's edge fades out of that slice so they are not applied twice.
        let clip_start = dialogue["timelineStartMillis"]
            .as_u64()
            .ok_or_else(invalid)?;
        let clip_end = clip_end(dialogue, clip_start).ok_or_else(invalid)?;
        if self.start_ms
            < clip_start.saturating_add(dialogue["fadeInMillis"].as_u64().ok_or_else(invalid)?)
            || self.end_ms
                > clip_end.saturating_sub(dialogue["fadeOutMillis"].as_u64().ok_or_else(invalid)?)
        {
            return Err(invalid());
        }
        if let Some(hall) = &self.hall_tone {
            let (hall_track, _) = self.target(tracks, &hall.clip_id)?;
            if hall_track["id"] == dialogue_track["id"]
                || hall_track["id"] == room_track["id"]
                || !(-2400..=-100).contains(&hall.gain_centibels)
            {
                return Err(invalid());
            }
        }
        Ok(())
    }

    fn target<'a>(&self, tracks: &'a [Value], id: &str) -> Result<(&'a Value, &'a Value), String> {
        let (track, clip) = tracks
            .iter()
            .find_map(|track| {
                let clip = track["clips"]
                    .as_array()?
                    .iter()
                    .find(|clip| clip["id"] == id)?;
                Some((track, clip))
            })
            .ok_or_else(invalid)?;
        let start = clip["timelineStartMillis"].as_u64().ok_or_else(invalid)?;
        let end = clip_end(clip, start).ok_or_else(invalid)?;
        if track["id"].as_str().is_none()
            || track["muted"] == true
            || clip["muted"] == true
            || clip["sceneEnvelopeAvailable"] != true
            || self.start_ms < start
            || self.end_ms > end
        {
            return Err(invalid());
        }
        Ok((track, clip))
    }
}

fn clip_end(clip: &Value, start: u64) -> Option<u64> {
    start.checked_add(
        clip["sourceEndMillis"]
            .as_u64()?
            .checked_sub(clip["sourceStartMillis"].as_u64()?)?,
    )
}

#[cfg(test)]
mod tests;
