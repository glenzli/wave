//! Composition-time transformations for an explicitly adopted voice source.
//! Immutable source ranges and pinned adjustment revisions survive every cut.

use super::{
    AssemblyClip, AssemblySourceRole, AssemblyTrack, MAX_ASSEMBLY_DURATION_MILLIS,
    MAX_ASSEMBLY_TRACKS, SoundAssembly,
};
use crate::{AssemblyClipId, AssemblyTrackId, AssetId, FadeCurve};
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum DubbingMode {
    Overlay,
    Replace,
    Insert,
}

/// A selection in the saved assembly's composition-time coordinate.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DubbingPlacement {
    pub track_id: AssemblyTrackId,
    pub clip_id: Option<AssemblyClipId>,
    pub start_ms: u64,
    pub end_ms: u64,
}

impl DubbingPlacement {
    /// Validates a target before any external generation or adoption.
    ///
    /// # Errors
    /// Rejects missing targets, invalid ranges and an unavailable overlay track.
    pub fn validate(self, assembly: &SoundAssembly, mode: DubbingMode) -> Result<(), String> {
        let track = assembly
            .tracks()
            .iter()
            .find(|t| t.id() == self.track_id)
            .ok_or("the selected track is no longer available")?;
        if self.start_ms > assembly.duration_millis()
            || self.end_ms > assembly.duration_millis()
            || match mode {
                DubbingMode::Insert => self.start_ms != self.end_ms,
                _ => self.start_ms >= self.end_ms,
            }
        {
            return Err("invalid dubbing time range for this project".into());
        }
        if let Some(id) = self.clip_id {
            let clip = track
                .clips()
                .iter()
                .find(|c| c.id() == id)
                .ok_or("the selected clip is no longer available")?;
            if mode == DubbingMode::Replace
                && (self.start_ms < clip.timeline_start_millis()
                    || self.end_ms > clip.timeline_end_millis())
            {
                return Err("replacement range must lie inside the selected clip".into());
            }
        }
        if mode == DubbingMode::Replace
            && !track.clips().iter().any(|clip| {
                self.clip_id.is_none_or(|id| id == clip.id())
                    && clip.timeline_start_millis() < self.end_ms
                    && clip.timeline_end_millis() > self.start_ms
            })
        {
            return Err("there is no audio to replace in the selected range".into());
        }
        if mode == DubbingMode::Overlay && assembly.tracks().len() >= MAX_ASSEMBLY_TRACKS {
            return Err("overlay requires an available track (maximum eight)".into());
        }
        Ok(())
    }
}

/// One complete new composition, with the new voice clip identified for selection.
#[derive(Debug, Clone)]
pub struct DubbedAssembly {
    pub document: SoundAssembly,
    pub clip_id: AssemblyClipId,
}

/// Creates a new arrangement from a validated placement. The caller admits and
/// pins the voice asset and publishes the complete document in one transaction.
///
/// # Errors
/// Rejects an invalid target, a too-long replacement, or any capacity limit.
pub fn dub_assembly(
    original: &SoundAssembly,
    mode: DubbingMode,
    placement: DubbingPlacement,
    voice_asset: AssetId,
    duration_ms: u64,
    overlay_name: &str,
) -> Result<DubbedAssembly, String> {
    placement.validate(original, mode)?;
    if duration_ms == 0
        || (mode == DubbingMode::Replace && duration_ms > placement.end_ms - placement.start_ms)
        || placement
            .start_ms
            .checked_add(duration_ms)
            .is_none_or(|end| end > MAX_ASSEMBLY_DURATION_MILLIS)
    {
        return Err("voice duration exceeds the available project range".into());
    }
    let clip_id = AssemblyClipId::new();
    let voice = AssemblyClip::new(
        clip_id,
        voice_asset,
        0,
        0,
        duration_ms,
        placement.start_ms,
        0,
        0,
        0,
        0,
        FadeCurve::Linear,
        FadeCurve::Linear,
        false,
    )
    .map_err(|e| e.to_string())?
    .with_source_role(AssemblySourceRole::Material);
    let mut document = original.clone();
    match mode {
        DubbingMode::Overlay => document.tracks.push(
            AssemblyTrack::new(
                AssemblyTrackId::new(),
                overlay_name.into(),
                0,
                0,
                false,
                original.tracks().iter().any(AssemblyTrack::solo),
                vec![voice],
            )
            .map_err(|e| e.to_string())?,
        ),
        DubbingMode::Replace => {
            let track = document
                .tracks
                .iter_mut()
                .find(|t| t.id() == placement.track_id)
                .ok_or("the selected track is no longer available")?;
            let mut clips = Vec::new();
            for clip in &track.clips {
                if placement.clip_id.is_none_or(|id| id == clip.id())
                    && clip.timeline_start_millis < placement.end_ms
                    && clip.timeline_end_millis() > placement.start_ms
                {
                    clips.extend(cut(clip, placement.start_ms, placement.end_ms, 0)?);
                } else {
                    clips.push(clip.clone());
                }
            }
            clips.push(voice);
            track.clips = clips;
        }
        DubbingMode::Insert => {
            for track in &mut document.tracks {
                let mut clips = Vec::new();
                for clip in &track.clips {
                    clips.extend(cut(
                        clip,
                        placement.start_ms,
                        placement.start_ms,
                        duration_ms,
                    )?);
                }
                if track.id() == placement.track_id {
                    clips.push(voice.clone());
                }
                track.clips = clips;
            }
            for marker in &mut document.markers {
                let start = if marker.start_millis() >= placement.start_ms {
                    shifted(marker.start_millis(), duration_ms)?
                } else {
                    marker.start_millis()
                };
                let end = marker
                    .end_millis()
                    .map(|end| {
                        if end > placement.start_ms {
                            shifted(end, duration_ms)
                        } else {
                            Ok(end)
                        }
                    })
                    .transpose()?;
                *marker =
                    super::AssemblyMarker::new(marker.id(), marker.name().to_owned(), start, end)
                        .map_err(|e| e.to_string())?;
            }
        }
    }
    document.validate().map_err(|e| e.to_string())?;
    Ok(DubbedAssembly { document, clip_id })
}

fn shifted(time: u64, delta: u64) -> Result<u64, String> {
    time.checked_add(delta)
        .filter(|v| *v <= MAX_ASSEMBLY_DURATION_MILLIS)
        .ok_or_else(|| "ripple insertion exceeds the four-hour project limit".into())
}

// The left and right portions keep their outer fades and source-time envelope.
// The newly cut edges have no added fade, matching the editor's split policy.
pub(super) fn cut(
    clip: &AssemblyClip,
    start: u64,
    end: u64,
    shift: u64,
) -> Result<Vec<AssemblyClip>, String> {
    let first = clip.timeline_start_millis;
    let last = clip.timeline_end_millis();
    if last <= start {
        return Ok(vec![clip.clone()]);
    }
    if first >= end {
        let mut moved = clip.clone();
        moved.timeline_start_millis = shifted(first, shift)?;
        return Ok(vec![moved]);
    }
    let mut pieces = Vec::with_capacity(2);
    if first < start {
        let mut left = clip.clone();
        left.source_end_millis = left.source_start_millis + start - first;
        left.fade_out_millis = 0;
        left.fade_in_millis = left.fade_in_millis.min(left.duration_millis());
        pieces.push(left);
    }
    if last > end {
        let mut right = clip.clone();
        if !pieces.is_empty() {
            right.id = AssemblyClipId::new();
        }
        right.source_start_millis += end - first;
        right.timeline_start_millis = shifted(end, shift)?;
        right.fade_in_millis = 0;
        right.fade_out_millis = right.fade_out_millis.min(right.duration_millis());
        pieces.push(right);
    }
    Ok(pieces)
}

#[cfg(test)]
mod tests;
