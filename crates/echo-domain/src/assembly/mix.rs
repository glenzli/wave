//! Authored insert order and one layer of post-fader routing to mix buses.

use std::collections::BTreeSet;

use serde::{Deserialize, Serialize};
use uuid::Uuid;

use super::{
    MAX_ASSEMBLY_TRACK_NAME_CHARACTERS, SoundAssembly, SoundAssemblyError, VolumeAutomation,
    validate_name,
};
use crate::adjustment as limits;

pub const MAX_ASSEMBLY_BUSES: usize = 8;
const MAX_ASSEMBLY_INSERTS: usize = 8;
const MIN_SEND_CENTIBELS: i16 = -6000;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(
    tag = "kind",
    rename_all = "snake_case",
    rename_all_fields = "camelCase"
)]
pub enum AssemblyInsert {
    HighPass {
        enabled: bool,
        cutoff_hertz: u16,
    },
    LowPass {
        enabled: bool,
        cutoff_hertz: u16,
    },
    Equalizer {
        enabled: bool,
        low_centibels: i16,
        mid_centibels: i16,
        mid_hertz: u16,
        high_centibels: i16,
    },
    DynamicEq {
        enabled: bool,
        frequency_hertz: u16,
        q_hundredths: u16,
        threshold_centibels: i16,
        range_centibels: i16,
        attack_millis: u16,
        release_millis: u16,
    },
    Compressor {
        enabled: bool,
        threshold_centibels: i16,
        ratio_tenths: u16,
        attack_millis: u16,
        release_millis: u16,
        makeup_centibels: i16,
    },
    SidechainCompressor {
        enabled: bool,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        key_track_id: Option<Uuid>,
        threshold_centibels: i16,
        ratio_tenths: u16,
        attack_millis: u16,
        hold_millis: u16,
        release_millis: u16,
        reduction_centibels: u16,
    },
    DeEsser {
        enabled: bool,
        frequency_hertz: u16,
        threshold_centibels: i16,
        reduction_centibels: u16,
    },
    Reverb {
        enabled: bool,
        mix_percent: u8,
        decay_millis: u16,
        pre_delay_millis: u16,
    },
    Delay {
        enabled: bool,
        delay_millis: u16,
        feedback_percent: u8,
        mix_percent: u8,
    },
}

impl AssemblyInsert {
    fn valid(&self) -> bool {
        match *self {
            Self::HighPass { cutoff_hertz, .. } => {
                (limits::MIN_LOW_CUT_HERTZ..=limits::MAX_LOW_CUT_HERTZ).contains(&cutoff_hertz)
            }
            Self::LowPass { cutoff_hertz, .. } => (limits::MIN_EQ_FREQUENCY_HERTZ
                ..=limits::MAX_EQ_FREQUENCY_HERTZ)
                .contains(&cutoff_hertz),
            Self::Equalizer {
                low_centibels,
                mid_centibels,
                mid_hertz,
                high_centibels,
                ..
            } => {
                (limits::MIN_EQ_FREQUENCY_HERTZ..=limits::MAX_EQ_FREQUENCY_HERTZ)
                    .contains(&mid_hertz)
                    && [low_centibels, mid_centibels, high_centibels]
                        .iter()
                        .all(|gain| {
                            (limits::MIN_EQ_GAIN_CENTIBELS..=limits::MAX_EQ_GAIN_CENTIBELS)
                                .contains(gain)
                        })
            }
            Self::DynamicEq {
                frequency_hertz,
                q_hundredths,
                threshold_centibels,
                range_centibels,
                attack_millis,
                release_millis,
                ..
            } => {
                (40..=16_000).contains(&frequency_hertz)
                    && (40..=800).contains(&q_hundredths)
                    && (-1200..=1200).contains(&range_centibels)
                    && valid_dynamics_times(threshold_centibels, attack_millis, release_millis)
            }
            Self::Compressor {
                threshold_centibels,
                ratio_tenths,
                attack_millis,
                release_millis,
                makeup_centibels,
                ..
            } => {
                valid_dynamics_times(threshold_centibels, attack_millis, release_millis)
                    && (limits::MIN_COMPRESSOR_RATIO_TENTHS..=limits::MAX_COMPRESSOR_RATIO_TENTHS)
                        .contains(&ratio_tenths)
                    && (0..=limits::MAX_COMPRESSOR_MAKEUP_CENTIBELS).contains(&makeup_centibels)
            }
            Self::SidechainCompressor {
                key_track_id,
                threshold_centibels,
                ratio_tenths,
                attack_millis,
                hold_millis,
                release_millis,
                reduction_centibels,
                ..
            } => {
                // The key may be unset or removed. Retain its identity so undo
                // can reconnect the same track and the saved effect can be reassigned.
                !key_track_id.is_some_and(|id| id.is_nil())
                    && valid_dynamics_times(threshold_centibels, attack_millis, release_millis)
                    && (limits::MIN_COMPRESSOR_RATIO_TENTHS..=limits::MAX_COMPRESSOR_RATIO_TENTHS)
                        .contains(&ratio_tenths)
                    && hold_millis <= 500
                    && reduction_centibels <= 1800
            }
            Self::DeEsser {
                frequency_hertz,
                threshold_centibels,
                reduction_centibels,
                ..
            } => {
                (limits::MIN_DE_ESSER_FREQUENCY_HERTZ..=limits::MAX_DE_ESSER_FREQUENCY_HERTZ)
                    .contains(&frequency_hertz)
                    && (limits::MIN_DE_ESSER_THRESHOLD_CENTIBELS
                        ..=limits::MAX_DE_ESSER_THRESHOLD_CENTIBELS)
                        .contains(&threshold_centibels)
                    && reduction_centibels <= limits::MAX_DE_ESSER_REDUCTION_CENTIBELS
            }
            Self::Reverb {
                mix_percent,
                decay_millis,
                pre_delay_millis,
                ..
            } => {
                mix_percent <= limits::MAX_REVERB_MIX_PERCENT
                    && (limits::MIN_REVERB_DECAY_MILLIS..=limits::MAX_REVERB_DECAY_MILLIS)
                        .contains(&decay_millis)
                    && pre_delay_millis <= limits::MAX_REVERB_PRE_DELAY_MILLIS
            }
            Self::Delay {
                delay_millis,
                feedback_percent,
                mix_percent,
                ..
            } => {
                (80..=2_000).contains(&delay_millis) && feedback_percent <= 90 && mix_percent <= 100
            }
        }
    }
}

fn valid_dynamics_times(threshold: i16, attack: u16, release: u16) -> bool {
    (limits::MIN_COMPRESSOR_THRESHOLD_CENTIBELS..=limits::MAX_COMPRESSOR_THRESHOLD_CENTIBELS)
        .contains(&threshold)
        && (limits::MIN_COMPRESSOR_ATTACK_MILLIS..=limits::MAX_COMPRESSOR_ATTACK_MILLIS)
            .contains(&attack)
        && (limits::MIN_COMPRESSOR_RELEASE_MILLIS..=limits::MAX_COMPRESSOR_RELEASE_MILLIS)
            .contains(&release)
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct AssemblySend {
    pub bus_id: Uuid,
    pub gain_centibels: i16,
}

/// A bus sums assigned track outputs and sends, applies its inserts and fader,
/// then feeds the main mix. Bus identities are independent of track order.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct AssemblyBus {
    pub id: Uuid,
    pub name: String,
    #[serde(default)]
    pub gain_centibels: i16,
    #[serde(default)]
    pub pan_percent: i8,
    #[serde(default)]
    pub muted: bool,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub inserts: Vec<AssemblyInsert>,
    #[serde(default, skip_serializing_if = "VolumeAutomation::is_default")]
    pub volume_automation: VolumeAutomation,
}

fn valid_chain(inserts: &[AssemblyInsert]) -> bool {
    inserts.len() <= MAX_ASSEMBLY_INSERTS && inserts.iter().all(AssemblyInsert::valid)
}

impl SoundAssembly {
    pub(super) fn validate_mix(&self) -> Result<(), SoundAssemblyError> {
        use SoundAssemblyError::InvalidMixer;
        let bus_ids: BTreeSet<_> = self.buses.iter().map(|bus| bus.id).collect();
        if bus_ids.len() != self.buses.len() || bus_ids.len() > MAX_ASSEMBLY_BUSES {
            return Err(InvalidMixer);
        }
        for bus in &self.buses {
            bus.volume_automation.validate()?;
            validate_name(&bus.name, MAX_ASSEMBLY_TRACK_NAME_CHARACTERS, InvalidMixer)?;
            if bus.id.is_nil()
                || !(limits::MIN_GAIN_CENTIBELS..=limits::MAX_GAIN_CENTIBELS)
                    .contains(&bus.gain_centibels)
                || !(super::MIN_ASSEMBLY_PAN_PERCENT..=super::MAX_ASSEMBLY_PAN_PERCENT)
                    .contains(&bus.pan_percent)
                || !valid_chain(&bus.inserts)
            {
                return Err(InvalidMixer);
            }
        }
        for track in &self.tracks {
            if !valid_chain(&track.inserts)
                || track.output_bus_id.is_some_and(|id| !bus_ids.contains(&id))
                || track.sends.len() > bus_ids.len()
            {
                return Err(InvalidMixer);
            }
            let mut targets = BTreeSet::new();
            for send in &track.sends {
                if !bus_ids.contains(&send.bus_id)
                    || track.output_bus_id == Some(send.bus_id)
                    || !(MIN_SEND_CENTIBELS..=0).contains(&send.gain_centibels)
                    || !targets.insert(send.bus_id)
                {
                    return Err(InvalidMixer);
                }
            }
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests;
