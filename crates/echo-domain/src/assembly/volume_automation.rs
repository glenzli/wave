//! Authored fader offsets at fixed positions on the assembly timeline.

use serde::{Deserialize, Serialize};

use super::{MAX_ASSEMBLY_DURATION_MILLIS, SoundAssemblyError};

pub const MAX_VOLUME_AUTOMATION_POINTS: usize = 512;
pub const MIN_VOLUME_AUTOMATION_CENTIBELS: i16 = -9_600;
pub const MAX_VOLUME_AUTOMATION_CENTIBELS: i16 = 1_200;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct VolumeAutomationPoint {
    pub timeline_millis: u64,
    pub gain_centibels: i16,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct VolumeAutomation {
    pub enabled: bool,
    pub points: Vec<VolumeAutomationPoint>,
}

impl VolumeAutomation {
    #[must_use]
    pub fn is_default(&self) -> bool {
        !self.enabled && self.points.is_empty()
    }

    /// Rejects malformed points even when the lane is bypassed.
    ///
    /// # Errors
    /// Rejects oversized, unordered, duplicate or out-of-range points.
    pub fn validate(&self) -> Result<(), SoundAssemblyError> {
        if self.points.len() > MAX_VOLUME_AUTOMATION_POINTS
            || self.points.iter().any(|point| {
                point.timeline_millis > MAX_ASSEMBLY_DURATION_MILLIS
                    || !(MIN_VOLUME_AUTOMATION_CENTIBELS..=MAX_VOLUME_AUTOMATION_CENTIBELS)
                        .contains(&point.gain_centibels)
            })
            || self
                .points
                .windows(2)
                .any(|pair| pair[0].timeline_millis >= pair[1].timeline_millis)
        {
            return Err(SoundAssemblyError::InvalidVolumeAutomation);
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests;
