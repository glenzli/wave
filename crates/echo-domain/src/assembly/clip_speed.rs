//! Placement and automation for a pitch-preserving rendered clip take.
use super::{AssemblyClip, AssemblyClipId, AssetId, GainEnvelopePoint, SoundAssembly};
use std::collections::BTreeMap;

impl AssemblyClip {
    #[must_use]
    pub fn speed_duration_millis(&self, percent: u16) -> Option<u64> {
        if !(50..=200).contains(&percent) || percent == 100 {
            return None;
        }
        let percent = u64::from(percent);
        Some((self.duration_millis() * 100 + percent / 2) / percent)
    }
}

impl SoundAssembly {
    /// Replaces the selected clip with a rendered take at its existing start.
    /// # Errors
    /// Rejects an unavailable clip or a replacement outside the project bounds.
    pub fn replace_clip_speed(
        &self,
        clip_id: AssemblyClipId,
        asset_id: AssetId,
        percent: u16,
    ) -> Result<Self, String> {
        let mut document = self.clone();
        let clip = document
            .tracks
            .iter_mut()
            .flat_map(|track| &mut track.clips)
            .find(|clip| clip.id == clip_id)
            .ok_or("clip no longer exists")?;
        let duration = clip
            .speed_duration_millis(percent)
            .ok_or("clip speed must be between 50 and 200 percent")?;
        let old_duration = clip.duration_millis();
        let scale = |millis| (millis * duration + old_duration / 2) / old_duration;
        let start = clip.source_start_millis;
        let end = clip.source_end_millis;
        let envelope = &clip.gain_envelope;
        if !envelope.points.is_empty() {
            let mut points = envelope
                .points
                .iter()
                .filter(|point| (start..=end).contains(&point.source_millis))
                .map(|point| (scale(point.source_millis - start), point.gain_centibels))
                .collect::<BTreeMap<_, _>>();
            if envelope.points[0].source_millis < start {
                points.insert(0, envelope.gain_at(start));
            }
            if envelope
                .points
                .last()
                .is_some_and(|point| point.source_millis > end)
            {
                points.insert(duration, envelope.gain_at(end));
            }
            clip.gain_envelope.points = points
                .into_iter()
                .map(|(source_millis, gain_centibels)| GainEnvelopePoint {
                    source_millis,
                    gain_centibels,
                })
                .collect();
        }
        clip.fade_in_millis = scale(clip.fade_in_millis);
        clip.fade_out_millis = duration - scale(old_duration - clip.fade_out_millis);
        clip.asset_id = asset_id;
        clip.adjustment_revision_id = 0;
        clip.source_start_millis = 0;
        clip.source_end_millis = duration;
        document.validate().map_err(|error| error.to_string())?;
        Ok(document)
    }
}

#[cfg(test)]
mod tests;
