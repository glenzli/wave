//! Join processed dialogue to its dry source inside the replacement only.
//! The verified model bytes and the final, auditioned bytes have separate hashes.
use super::{Result, error};
use hound::{SampleFormat, WavReader, WavWriter};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::{
    fs::File,
    io::{Cursor, Read},
    path::Path,
};

const SAMPLE_RATE: u32 = 48_000;
const CHANNELS: u16 = 2;
const EDGE_FRAMES: u32 = 15 * (SAMPLE_RATE / 1000);

#[derive(Clone, Debug, Deserialize, Serialize)]
pub(super) struct Evidence {
    pub(super) frames_per_edge: u32,
    pub(super) model_output_sha256: String,
}

pub(super) fn sha256(bytes: &[u8]) -> String {
    format!("{:x}", Sha256::digest(bytes))
}

pub(super) fn blend(
    input: &Path,
    input_sha256: &str,
    model_output: &[u8],
    frames: u32,
) -> Result<(Vec<u8>, u32)> {
    let max_source_bytes = u64::from(frames) * u64::from(CHANNELS) * 4 + 4096;
    let mut dry_bytes = Vec::new();
    File::open(input)
        .and_then(|file| file.take(max_source_bytes + 1).read_to_end(&mut dry_bytes))
        .map_err(error)?;
    if dry_bytes.len() as u64 > max_source_bytes || sha256(&dry_bytes) != input_sha256 {
        return Err(error("selection changed during denoise preparation"));
    }
    let mut dry = WavReader::new(Cursor::new(dry_bytes)).map_err(error)?;
    let mut wet = WavReader::new(Cursor::new(model_output)).map_err(error)?;
    let spec = wet.spec();
    let dry_spec = dry.spec();
    let sample_count = frames * u32::from(CHANNELS);
    if spec.channels != CHANNELS
        || spec.sample_rate != SAMPLE_RATE
        || spec.sample_format != SampleFormat::Float
        || spec.bits_per_sample != 32
        || dry_spec.channels != CHANNELS
        || dry_spec.sample_rate != SAMPLE_RATE
        || dry.len() != sample_count
        || wet.len() != sample_count
    {
        return Err(error("denoise splice has incompatible audio geometry"));
    }
    let edge = EDGE_FRAMES.min(frames.saturating_sub(1) / 2);
    if edge == 0 {
        return Ok((model_output.to_vec(), 0));
    }
    let mut dry_samples: Box<dyn Iterator<Item = hound::Result<f32>>> = match dry_spec.sample_format
    {
        SampleFormat::Float => Box::new(dry.samples::<f32>()),
        SampleFormat::Int => {
            let scale = 2_f32.powi(i32::from(dry_spec.bits_per_sample) - 1);
            Box::new(
                dry.samples::<i32>()
                    .map(move |sample| sample.map(|value| value as f32 / scale)),
            )
        }
    };
    let mut wet_samples = wet.samples::<f32>();
    let mut result = Vec::with_capacity(model_output.len());
    let mut writer = WavWriter::new(Cursor::new(&mut result), spec).map_err(error)?;
    for frame in 0..frames {
        let distance = frame.min(frames - 1 - frame);
        let progress = distance.min(edge) as f32 / edge as f32;
        let amount = progress * progress * (3.0 - 2.0 * progress);
        for _ in 0..CHANNELS {
            let dry = dry_samples
                .next()
                .ok_or_else(|| error("incomplete dry audio"))?
                .map_err(error)?;
            let wet = wet_samples
                .next()
                .ok_or_else(|| error("incomplete denoised audio"))?
                .map_err(error)?;
            let sample = dry * (1.0 - amount) + wet * amount;
            if !sample.is_finite() {
                return Err(error("denoise splice contains a non-finite sample"));
            }
            writer.write_sample(sample).map_err(error)?;
        }
    }
    writer.finalize().map_err(error)?;
    Ok((result, edge))
}

#[cfg(test)]
mod tests;
