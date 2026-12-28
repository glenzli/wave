//! Sample-aligned replacements for one selected clip's prepared source range.
//! The surrounding composition remains in its existing time coordinate.
use super::{
    AssemblyClip, AssemblySourceRole, AssemblyTrack, DubbingMode, DubbingPlacement, GainEnvelope,
    GainEnvelopePoint, SoundAssembly, dubbing,
};
use crate::{AssemblyClipId, AssemblyTrackId, AssetId, FadeCurve};
use std::collections::BTreeSet;

const DIALOGUE_GAIN_EDGE_MILLIS: u64 = 40;
const SOUND_REPLACEMENT_JOIN_MILLIS: u64 = 15;

enum SelectionEdges {
    Straight,
    Dialogue(u64),
    SoundReplacement,
}

/// Returns the replacement clip ids in candidate role order. Separation
/// places vocals in the target track and the accompaniment in a new track.
#[derive(Debug, Clone)]
pub struct ProcessedAssembly {
    pub document: SoundAssembly,
    pub clip_ids: Vec<AssemblyClipId>,
}

fn sliced_envelope(original: &GainEnvelope, start: u64, end: u64) -> GainEnvelope {
    if original.points.is_empty() {
        return original.clone();
    }
    let mut points = vec![GainEnvelopePoint {
        source_millis: 0,
        gain_centibels: original.gain_at(start),
    }];
    points.extend(
        original
            .points
            .iter()
            .filter(|point| point.source_millis > start && point.source_millis < end)
            .map(|point| GainEnvelopePoint {
                source_millis: point.source_millis - start,
                gain_centibels: point.gain_centibels,
            }),
    );
    points.push(GainEnvelopePoint {
        source_millis: end - start,
        gain_centibels: original.gain_at(end),
    });
    GainEnvelope {
        enabled: original.enabled,
        points,
    }
}

fn smooth_dialogue_gain(
    clip: &mut AssemblyClip,
    delta: i16,
    joins_left: bool,
    joins_right: bool,
) -> Result<(), String> {
    let start = clip.source_start_millis;
    let end = clip.source_end_millis;
    let duration = end - start;
    let edge = DIALOGUE_GAIN_EDGE_MILLIS.min(if joins_left && joins_right {
        duration / 2
    } else {
        duration
    });
    if edge == 0 {
        return Err("the selected gain repair is too short for a transition".into());
    }
    let existing = &clip.gain_envelope;
    let mut times = BTreeSet::from([start, end]);
    if existing.enabled {
        times.extend(
            existing
                .points
                .iter()
                .map(|point| point.source_millis)
                .filter(|&time| start < time && time < end),
        );
    }
    for step in 0..=8 {
        let distance = edge * step / 8;
        if joins_left {
            times.insert(start + distance);
        }
        if joins_right {
            times.insert(end - distance);
        }
    }
    let levels: Vec<_> = times
        .into_iter()
        .map(|time| {
            let left = if joins_left { time - start } else { edge };
            let right = if joins_right { end - time } else { edge };
            let progress = left.min(right).min(edge) as f64 / edge as f64;
            let amount = progress * progress * (3.0 - 2.0 * progress);
            let prior = if existing.enabled && !existing.points.is_empty() {
                existing.gain_at(time)
            } else {
                0
            };
            (
                time,
                i32::from(clip.gain_centibels)
                    + i32::from(prior)
                    + (f64::from(delta) * amount).round() as i32,
            )
        })
        .collect();
    // Preserve the authored fader where possible. Rebase only when the
    // combined curve needs a different fader to fit the envelope's bounds.
    let lower = (levels.iter().map(|(_, level)| *level).max().unwrap() - 1200).max(-2400);
    let upper = (levels.iter().map(|(_, level)| *level).min().unwrap() + 9600).min(1200);
    if lower > upper {
        return Err("the dialogue repair exceeds the clip gain envelope range".into());
    }
    let base = i32::from(clip.gain_centibels).clamp(lower, upper);
    clip.gain_centibels = base as i16;
    clip.gain_envelope = GainEnvelope {
        enabled: true,
        points: levels
            .into_iter()
            .map(|(source_millis, level)| GainEnvelopePoint {
                source_millis,
                gain_centibels: (level - base) as i16,
            })
            .collect(),
    };
    Ok(())
}

/// Performs one exact replacement or separates a selected interval into two
/// aligned clips, preserving track mix, clip gain, fade and automation.
/// # Errors
/// A range crossing part of an authored clip fade must first be widened.
/// Capacity and duration violations also reject the entire edit.
pub fn apply_audio_edit(
    original: &SoundAssembly,
    placement: DubbingPlacement,
    candidates: &[AssetId],
    accompaniment_name: &str,
) -> Result<ProcessedAssembly, String> {
    placement.validate(original, DubbingMode::Replace)?;
    if !(1..=2).contains(&candidates.len()) {
        return Err("audio edit needs one or two candidates".into());
    }
    let id = placement
        .clip_id
        .ok_or("select one clip for audio editing")?;
    let track_index = original
        .tracks
        .iter()
        .position(|track| track.id == placement.track_id)
        .ok_or("target track missing")?;
    let track = &original.tracks[track_index];
    let clip = track
        .clips
        .iter()
        .find(|clip| clip.id == id)
        .ok_or("target clip missing")?;
    let start = placement.start_ms;
    let end = placement.end_ms;
    let clip_start = clip.timeline_start_millis;
    let clip_end = clip.timeline_end_millis();
    let fade_in_end = clip_start + clip.fade_in_millis;
    let fade_out_start = clip_end - clip.fade_out_millis;
    // Splitting an active fade in its middle cannot represent the exact
    // remaining curve with the ordinary clip fade parameters.
    if [start, end].iter().any(|&position| {
        (clip_start < position && position < fade_in_end)
            || (fade_out_start < position && position < clip_end)
    }) {
        return Err("range intersects part of an existing clip fade".into());
    }
    let source_start = clip.source_start_millis + start - clip_start;
    let duration = end - start;
    let envelope = sliced_envelope(&clip.gain_envelope, source_start, source_start + duration);
    let mut replacements = Vec::with_capacity(candidates.len());
    for asset_id in candidates {
        let replacement = AssemblyClip::new(
            AssemblyClipId::new(),
            *asset_id,
            0,
            0,
            duration,
            start,
            clip.gain_centibels,
            clip.pan_percent,
            if start == clip_start {
                clip.fade_in_millis
            } else {
                0
            },
            if end == clip_end {
                clip.fade_out_millis
            } else {
                0
            },
            clip.fade_in_curve,
            clip.fade_out_curve,
            clip.muted,
        )
        .map_err(|e| e.to_string())?
        .with_source_role(AssemblySourceRole::Material);
        let mut replacement = replacement;
        replacement.gain_envelope = envelope.clone();
        replacements.push(replacement);
    }
    let mut document = original.clone();
    let edited = &mut document.tracks[track_index];
    let mut clips = Vec::new();
    for existing in &edited.clips {
        if existing.id == id {
            clips.extend(dubbing::cut(existing, start, end, 0)?);
            clips.push(replacements[0].clone());
        } else {
            clips.push(existing.clone());
        }
    }
    edited.clips = clips;
    if let Some(accompaniment) = replacements.get(1) {
        let new_track = AssemblyTrack::new(
            AssemblyTrackId::new(),
            accompaniment_name.into(),
            track.gain_centibels,
            track.pan_percent,
            track.muted,
            track.solo,
            vec![accompaniment.clone()],
        )
        .map_err(|e| e.to_string())?;
        document.tracks.insert(track_index + 1, new_track);
    }
    document.validate().map_err(|e| e.to_string())?;
    Ok(ProcessedAssembly {
        document,
        clip_ids: replacements.iter().map(AssemblyClip::id).collect(),
    })
}

impl SoundAssembly {
    /// Edit one exact interval of a pinned clip. Trimming keeps only this
    /// interval in that clip, with its original composition-time coordinates.
    /// Without trim, the portions outside the interval remain on the timeline.
    /// # Errors
    /// Rejects invalid ranges, partial fades, out-of-range gain and capacity violations.
    pub fn edit_clip_selection(
        &self,
        placement: DubbingPlacement,
        trim: bool,
        replacement_asset: Option<AssetId>,
        gain_delta: Option<i16>,
    ) -> Result<ProcessedAssembly, String> {
        self.edit_selection(
            placement,
            trim,
            replacement_asset,
            gain_delta,
            SelectionEdges::Straight,
        )
    }

    /// Edit a dialogue interval, easing local gain back to the original at
    /// an internal cut. Use the pinned end even when a later repair has
    /// already split this clip. Original pieces keep their authored envelopes.
    /// # Errors
    /// Rejects incompatible ranges, fades and gain curves.
    pub fn edit_dialogue_selection(
        &self,
        placement: DubbingPlacement,
        replacement_asset: Option<AssetId>,
        gain_delta: Option<i16>,
        original_end_millis: u64,
    ) -> Result<ProcessedAssembly, String> {
        self.edit_selection(
            placement,
            false,
            replacement_asset,
            gain_delta,
            SelectionEdges::Dialogue(original_end_millis),
        )
    }

    /// Replace a selected interval with project-owned material. Internal joins
    /// crossfade entirely inside the selection while retaining the original
    /// clip's gain, envelope and track routing.
    /// # Errors
    /// Rejects invalid ranges, partial fades and capacity violations.
    pub fn replace_sound_material(
        &self,
        placement: DubbingPlacement,
        asset: AssetId,
    ) -> Result<ProcessedAssembly, String> {
        self.edit_selection(
            placement,
            false,
            Some(asset),
            None,
            SelectionEdges::SoundReplacement,
        )
    }

    fn edit_selection(
        &self,
        placement: DubbingPlacement,
        trim: bool,
        replacement_asset: Option<AssetId>,
        gain_delta: Option<i16>,
        edges: SelectionEdges,
    ) -> Result<ProcessedAssembly, String> {
        placement.validate(self, DubbingMode::Replace)?;
        let target = placement.clip_id.ok_or("select one clip")?;
        let mut document = self.clone();
        let track = document
            .tracks
            .iter_mut()
            .find(|track| track.id == placement.track_id)
            .ok_or("target track missing")?;
        let index = track
            .clips
            .iter()
            .position(|clip| clip.id == target)
            .ok_or("target clip missing")?;
        let clip = &track.clips[index];
        let first = clip.timeline_start_millis;
        let last = clip.timeline_end_millis();
        let start = placement.start_ms;
        let end = placement.end_ms;
        if [start, end].iter().any(|&time| {
            (first < time && time < first + clip.fade_in_millis)
                || (last - clip.fade_out_millis < time && time < last)
        }) {
            return Err("range intersects part of an existing clip fade".into());
        }
        let join = if matches!(edges, SelectionEdges::SoundReplacement) {
            SOUND_REPLACEMENT_JOIN_MILLIS.min((end - start) / 2)
        } else {
            0
        };
        let join_in = if start > first { join } else { 0 };
        let join_out = if end < last { join } else { 0 };
        let mut pieces = if trim {
            Vec::new()
        } else {
            dubbing::cut(clip, start + join_in, end - join_out, 0)?
        };
        for piece in &mut pieces {
            if piece.timeline_start_millis < start && join_in != 0 {
                piece.fade_out_millis = join_in;
                piece.fade_out_curve = FadeCurve::Linear;
            } else if piece.timeline_start_millis > start && join_out != 0 {
                piece.fade_in_millis = join_out;
                piece.fade_in_curve = FadeCurve::Linear;
            }
        }
        let mut edited = clip.clone();
        if !pieces.is_empty() {
            edited.id = AssemblyClipId::new();
        }
        edited.source_start_millis += start - first;
        edited.source_end_millis = edited.source_start_millis + end - start;
        edited.timeline_start_millis = start;
        edited.fade_in_millis = if start == first {
            clip.fade_in_millis
        } else {
            join_in
        };
        edited.fade_out_millis = if end == last {
            clip.fade_out_millis
        } else {
            join_out
        };
        if join_in != 0 {
            edited.fade_in_curve = FadeCurve::Linear;
        }
        if join_out != 0 {
            edited.fade_out_curve = FadeCurve::Linear;
        }
        let static_gain = edited
            .gain_centibels
            .checked_add(gain_delta.unwrap_or(0))
            .ok_or("clip gain out of range")?;
        if let Some(asset) = replacement_asset {
            edited.asset_id = asset;
            edited.adjustment_revision_id = 0;
            edited.source_role = AssemblySourceRole::Material;
            edited.gain_envelope = sliced_envelope(
                &clip.gain_envelope,
                edited.source_start_millis,
                edited.source_end_millis,
            );
            edited.source_start_millis = 0;
            edited.source_end_millis = end - start;
        }
        if let (SelectionEdges::Dialogue(original_end), Some(delta)) = (edges, gain_delta)
            && (start > first || end < original_end)
        {
            if !(-2400..=1200).contains(&static_gain) {
                return Err("clip gain out of range".into());
            }
            smooth_dialogue_gain(&mut edited, delta, start > first, end < original_end)?;
        } else {
            edited.gain_centibels = static_gain;
        }
        let id = edited.id;
        let index_in_pieces = usize::from(
            pieces
                .first()
                .is_some_and(|piece| piece.timeline_start_millis < start),
        );
        pieces.insert(index_in_pieces, edited);
        track.clips.splice(index..=index, pieces);
        document.validate().map_err(|e| e.to_string())?;
        Ok(ProcessedAssembly {
            document,
            clip_ids: vec![id],
        })
    }

    /// Place one material on the named track, or on a fresh track if omitted.
    /// # Errors
    /// Rejects unavailable tracks and invalid time or capacity.
    pub fn place_material(
        &mut self,
        asset: AssetId,
        start_ms: u64,
        duration_ms: u64,
        track_id: Option<AssemblyTrackId>,
        new_track_name: &str,
    ) -> Result<AssemblyClipId, String> {
        let id = AssemblyClipId::new();
        let clip = AssemblyClip::new(
            id,
            asset,
            0,
            0,
            duration_ms,
            start_ms,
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
        let mut next = self.clone();
        if let Some(track_id) = track_id {
            next.tracks
                .iter_mut()
                .find(|track| track.id == track_id)
                .ok_or("sound destination track is missing")?
                .clips
                .push(clip);
        } else {
            next.tracks.push(
                AssemblyTrack::new(
                    AssemblyTrackId::new(),
                    new_track_name.into(),
                    0,
                    0,
                    false,
                    self.tracks.iter().any(AssemblyTrack::solo),
                    vec![clip],
                )
                .map_err(|e| e.to_string())?,
            );
        }
        next.validate().map_err(|e| e.to_string())?;
        *self = next;
        Ok(id)
    }
}

#[cfg(test)]
mod tests;
