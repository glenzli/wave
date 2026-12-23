//! Bounded, Qt-independent file rendering through the existing native exporter.
//! The caller owns graph admission and publication; this module only writes a
//! fresh candidate, and removes its own incomplete file on failure.
use crate::{BridgeError, BridgeErrorKind, ffi, native_path};
use std::{
    fs::{self, File, OpenOptions},
    io::{Seek, SeekFrom, Write},
    path::Path,
    time::{Duration, Instant},
};

/// One engine equalizer band in stable integer units. Filter kinds are
/// 0 bell, 1 low shelf, 2 high shelf and 3 notch; the engine owns coefficients.
#[derive(Debug, Clone, Copy)]
pub struct EqualizerBand {
    pub enabled: bool,
    pub filter_kind: u8,
    pub frequency_hertz: u16,
    pub q_hundredths: u16,
    pub gain_centibels: i16,
}

/// Headless projection over the default graph: source controls and native tone DSP.
#[derive(Debug, Clone, Copy)]
pub struct RenderControls {
    pub trim_start_millis: u64,
    pub trim_end_millis: u64,
    pub fade_in_millis: u64,
    pub fade_out_millis: u64,
    pub gain_centibels: i16,
    pub low_cut_hertz: u16,
    pub equalizer_enabled: bool,
    pub equalizer_bands: [EqualizerBand; 6],
}

/// One Original-time source segment in the existing native plan's wire units.
/// State is 0 audible, 1 muted or 2 hidden; fade curves are 0 linear, 1 smooth
/// or 2 equal power. The existing SourceEditPlan owns timeline validation.
#[derive(Debug, Clone, Copy)]
pub struct SourceSegment {
    pub source_start_millis: u64,
    pub source_end_millis: u64,
    pub state: u8,
    pub gain_centibels: i16,
    pub fade_in_millis: u64,
    pub fade_out_millis: u64,
    pub fade_in_curve: u8,
    pub fade_out_curve: u8,
    pub gap_after_millis: u64,
}

/// Delivery conversion after the authored 48 kHz stereo DSP graph.
#[derive(Debug, Clone)]
pub struct ExportProfile {
    pub format: String,
    pub sample_rate: u32,
    pub channels: u32,
    pub bitrate_kbps: u32,
}
impl Default for ExportProfile {
    fn default() -> Self {
        Self {
            format: "wav_pcm24".into(),
            sample_rate: 48000,
            channels: 2,
            bitrate_kbps: 192,
        }
    }
}
impl ExportProfile {
    fn wire(&self) -> ffi::FfiRenderProfile {
        ffi::FfiRenderProfile {
            format: self.format.clone(),
            sample_rate: self.sample_rate,
            channels: self.channels,
            bitrate_kbps: self.bitrate_kbps,
        }
    }
}
/// Validates through the same native owner used by GUI delivery and reports
/// whether the linked FFmpeg build contains the exact encoder.
///
/// # Errors
/// Returns the native profile validator's error for unsupported settings.
pub fn profile_available(profile: &ExportProfile) -> Result<bool, BridgeError> {
    Ok(ffi::render_profile_available_bridge(&profile.wire())?)
}

/// Delivery PCM measurements and frames before encoding, plus encoded byte size.
/// MP3/AAC decoding may add priming/padding; this is not decoded lossy metering.
/// The caller verifies the candidate and owns the publication receipt.
#[derive(Debug)]
pub struct RenderEvidence {
    pub frame_count: u64,
    pub size_bytes: u64,
    pub sample_rate: u32,
    pub channel_count: u32,
    pub bit_depth: u16,
    pub integrated_lufs: f32,
    pub true_peak_dbtp: f32,
}

pub(crate) struct RenderSink {
    file: File,
    deadline: Instant,
}
impl RenderSink {
    pub(crate) fn write(&mut self, bytes: &[u8]) -> std::io::Result<()> {
        self.file.write_all(bytes)
    }
    pub(crate) fn seek(&mut self, offset: u64) -> std::io::Result<()> {
        self.file.seek(SeekFrom::Start(offset)).map(|_| ())
    }
    pub(crate) fn expired(&self) -> bool {
        Instant::now() >= self.deadline
    }
}
fn failure(error: impl std::fmt::Display) -> BridgeError {
    BridgeError::new(BridgeErrorKind::EngineRejected, error.to_string())
}

/// Renders a canonical 48 kHz stereo PCM24 WAV into a new absolute candidate.
/// No existing file is truncated, and no Catalog or original is modified.
/// The cooperative deadline covers rendering, not arbitrary blocking input I/O.
///
/// # Errors
/// Rejects invalid controls, existing candidates, native failures or deadlines.
pub fn candidate(
    source: &Path,
    output: &Path,
    controls: RenderControls,
    comment: &str,
    timeout_ms: u32,
) -> Result<RenderEvidence, BridgeError> {
    candidate_with_profile(
        source,
        output,
        controls,
        &ExportProfile::default(),
        comment,
        timeout_ms,
    )
}

/// Renders a new delivery candidate using the shared native profile and encoder.
///
/// # Errors
/// Rejects invalid controls/profiles, missing encoders, existing candidates,
/// native failures or cooperative deadlines. No existing file is truncated.
pub fn candidate_with_profile(
    source: &Path,
    output: &Path,
    controls: RenderControls,
    profile: &ExportProfile,
    comment: &str,
    timeout_ms: u32,
) -> Result<RenderEvidence, BridgeError> {
    candidate_with_timeline(source, output, controls, profile, &[], comment, timeout_ms)
}

/// Renders a bounded source timeline through the existing native plan and exporter.
/// Empty segments preserve the historical implicit identity timeline.
///
/// # Errors
/// Rejects invalid controls/timelines/profiles, missing encoders, existing
/// candidates, native failures or deadlines. Removes only its own failed file.
pub fn candidate_with_timeline(
    source: &Path,
    output: &Path,
    controls: RenderControls,
    profile: &ExportProfile,
    segments: &[SourceSegment],
    comment: &str,
    timeout_ms: u32,
) -> Result<RenderEvidence, BridgeError> {
    if segments.len() > 128 {
        return Err(failure("source timeline must not exceed 128 segments"));
    }
    let duration = controls
        .trim_end_millis
        .checked_sub(controls.trim_start_millis)
        .filter(|duration| *duration > 0)
        .ok_or_else(|| failure("invalid source trim"))?;
    if !output.is_absolute()
        || !(1..=30_000).contains(&timeout_ms)
        || !(-2400..=1200).contains(&controls.gain_centibels)
        || (controls.low_cut_hertz != 0 && !(20..=240).contains(&controls.low_cut_hertz))
        || controls.equalizer_bands.iter().any(|b| {
            b.filter_kind > 3
                || !(20..=20_000).contains(&b.frequency_hertz)
                || !(10..=2_000).contains(&b.q_hundredths)
                || !(-1200..=1200).contains(&b.gain_centibels)
        })
        || controls.fade_in_millis > duration
        || controls.fade_out_millis > duration - controls.fade_in_millis
    {
        return Err(failure(
            "invalid render controls, candidate path or deadline",
        ));
    }
    if !profile_available(profile)? {
        return Err(failure(
            "[encoder_unavailable] linked FFmpeg has no requested encoder",
        ));
    }
    let source = native_path(source)?;
    let file = OpenOptions::new()
        .read(true)
        .write(true)
        .create_new(true)
        .open(output)
        .map_err(failure)?;
    // From here on this operation, and only this operation, owns the candidate.
    let mut sink = RenderSink {
        file,
        deadline: Instant::now() + Duration::from_millis(u64::from(timeout_ms)),
    };
    let result = (|| {
        let wire = ffi::render_audio_bridge(
            &source,
            &ffi::FfiRenderControls {
                trim_start_millis: controls.trim_start_millis,
                trim_end_millis: controls.trim_end_millis,
                fade_in_millis: controls.fade_in_millis,
                fade_out_millis: controls.fade_out_millis,
                gain_centibels: controls.gain_centibels,
                low_cut_hertz: controls.low_cut_hertz,
                equalizer_enabled: controls.equalizer_enabled,
                equalizer_bands: controls
                    .equalizer_bands
                    .iter()
                    .map(|b| ffi::FfiRenderEqualizerBand {
                        enabled: b.enabled,
                        filter_kind: b.filter_kind,
                        frequency_hertz: b.frequency_hertz,
                        q_hundredths: b.q_hundredths,
                        gain_centibels: b.gain_centibels,
                    })
                    .collect(),
                edit_segments: segments
                    .iter()
                    .map(|s| ffi::FfiRenderSegment {
                        source_start_millis: s.source_start_millis,
                        source_end_millis: s.source_end_millis,
                        state: s.state,
                        gain_centibels: s.gain_centibels,
                        fade_in_millis: s.fade_in_millis,
                        fade_out_millis: s.fade_out_millis,
                        fade_in_curve: s.fade_in_curve,
                        fade_out_curve: s.fade_out_curve,
                        gap_after_millis: s.gap_after_millis,
                    })
                    .collect(),
            },
            &profile.wire(),
            &mut sink,
            comment,
        )?;
        if sink.expired() {
            return Err(failure("[render_cancelled] render deadline elapsed"));
        }
        sink.file.sync_all().map_err(failure)?;
        Ok(RenderEvidence {
            frame_count: wire.frame_count,
            size_bytes: wire.size_bytes,
            sample_rate: wire.sample_rate,
            channel_count: wire.channel_count,
            bit_depth: wire.bit_depth,
            integrated_lufs: wire.integrated_lufs,
            true_peak_dbtp: wire.true_peak_dbtp,
        })
    })();
    drop(sink);
    if result.is_err() {
        let _ = fs::remove_file(output);
    }
    result
}

#[cfg(test)]
mod tests;
