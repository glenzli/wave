//! Delivery profile contract and probe policy for the shared saved-state host.
//! The existing native AudioExportProfile owns validation and encoder selection.
use super::{Result, failure};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub(super) enum DeliveryFormat {
    WavPcm16,
    WavPcm24,
    WavFloat32,
    Flac24,
    Mp3,
    AacM4a,
}
impl DeliveryFormat {
    const ALL: [Self; 6] = [
        Self::WavPcm16,
        Self::WavPcm24,
        Self::WavFloat32,
        Self::Flac24,
        Self::Mp3,
        Self::AacM4a,
    ];
    pub(super) const fn name(self) -> &'static str {
        match self {
            Self::WavPcm16 => "wav_pcm16",
            Self::WavPcm24 => "wav_pcm24",
            Self::WavFloat32 => "wav_float32",
            Self::Flac24 => "flac24",
            Self::Mp3 => "mp3",
            Self::AacM4a => "aac_m4a",
        }
    }
    pub(super) const fn extension(self) -> &'static str {
        match self {
            Self::Flac24 => "flac",
            Self::Mp3 => "mp3",
            Self::AacM4a => "m4a",
            _ => "wav",
        }
    }
    const fn codec(self) -> &'static str {
        match self {
            Self::WavPcm16 => "pcm_s16le",
            Self::WavPcm24 => "pcm_s24le",
            Self::WavFloat32 => "pcm_f32le",
            Self::Flac24 => "flac",
            Self::Mp3 => "mp3",
            Self::AacM4a => "aac",
        }
    }
    pub(super) const fn bit_depth(self) -> u16 {
        match self {
            Self::WavPcm16 => 16,
            Self::WavFloat32 => 32,
            Self::Mp3 | Self::AacM4a => 0,
            _ => 24,
        }
    }
    const fn lossy(self) -> bool {
        matches!(self, Self::Mp3 | Self::AacM4a)
    }
}
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct DeliveryProfile {
    pub format: DeliveryFormat,
    #[serde(default = "default_rate")]
    pub sample_rate: u32,
    #[serde(default = "default_channels")]
    pub channels: u32,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub bitrate_kbps: Option<u32>,
}
const fn default_rate() -> u32 {
    48000
}
const fn default_channels() -> u32 {
    2
}
impl Default for DeliveryProfile {
    fn default() -> Self {
        Self {
            format: DeliveryFormat::WavPcm24,
            sample_rate: default_rate(),
            channels: default_channels(),
            bitrate_kbps: None,
        }
    }
}
impl DeliveryProfile {
    pub(super) fn native(&self) -> echo_bridge::render::ExportProfile {
        echo_bridge::render::ExportProfile {
            format: self.format.name().into(),
            sample_rate: self.sample_rate,
            channels: self.channels,
            bitrate_kbps: self.bitrate_kbps.unwrap_or(192),
        }
    }
    pub(super) fn validate(&self, require_encoder: bool) -> Result<()> {
        if !self.format.lossy() && self.bitrate_kbps.is_some() {
            return Err(failure(
                "bitrate_kbps is allowed only for MP3/AAC; lossless profiles derive precision from format",
            ));
        }
        let available = echo_bridge::render::profile_available(&self.native())
            .map_err(|e| failure(e.message))?;
        if require_encoder && !available {
            return Err(failure(
                "[encoder_unavailable] linked FFmpeg has no requested encoder",
            ));
        }
        Ok(())
    }
    pub(super) fn matches_probe(&self, probe: &echo_bridge::AudioProbe, frames: u64) -> bool {
        let duration = frames.saturating_mul(1000) / u64::from(self.sample_rate.max(1));
        // Lossy container durations can include encoder priming and packet padding.
        // Bound this to four codec frames, not an arbitrary long-file tolerance.
        let packet = match self.format {
            DeliveryFormat::Mp3 => 1152,
            DeliveryFormat::AacM4a => 1024,
            _ => 0,
        };
        let tolerance = 2 + packet * 4 * 1000 / u64::from(self.sample_rate.max(1));
        let container = match self.format {
            DeliveryFormat::AacM4a => "mov",
            _ => self.format.extension(),
        };
        probe.has_audio
            && probe.codec_name == self.format.codec()
            && probe
                .container_format
                .split(',')
                .any(|value| value == container)
            && probe.sample_rate == self.sample_rate
            && probe.channel_count == self.channels
            && probe.bit_depth == self.format.bit_depth()
            && probe.duration_millis.abs_diff(duration) <= tolerance
    }
}
pub(super) fn capabilities() -> Value {
    let formats: Vec<Value> = DeliveryFormat::ALL.into_iter().map(|format| {
        let profile = DeliveryProfile { format, ..DeliveryProfile::default() };
        let available = echo_bridge::render::profile_available(&profile.native()).unwrap_or(false);
        json!({"format":format,"extension":format.extension(),"codec":format.codec(),"bit_depth":format.bit_depth(),
            "encoder_available":available,"unavailable_error":"encoder_unavailable",
            "sample_rates":if format.lossy() {vec![44100,48000]} else {vec![44100,48000,96000]},
            "channels":[1,2],"bitrate_kbps":if format.lossy() {Some(vec![128,192,256,320])} else {None},
            "loudness_scope":if format.lossy() {"pre_encoding_delivery_pcm"} else {"delivery_pcm"}})
    }).collect();
    json!({"formats":formats,"default":DeliveryProfile::default(),"encoder_check":"linked_native_ffmpeg_no_file_or_network",
        "profile_scope":"export_only","preview_profile":"fixed_wav_pcm24_48000_stereo","dsp_sample_rate":48000,"dsp_channels":2,
        "sample_rate_conversion":"after_authored_dsp","lossy_duration":"container_may_include_encoder_priming_and_padding"})
}

#[cfg(test)]
mod tests;
