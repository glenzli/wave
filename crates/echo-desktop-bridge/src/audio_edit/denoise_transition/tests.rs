use super::*;
use hound::WavSpec;

#[test]
fn inside_edge_ramps_keep_dry_endpoints_and_model_interior() {
    let directory = tempfile::tempdir().unwrap();
    let source = directory.path().join("selection.wav");
    let spec = WavSpec {
        channels: CHANNELS,
        sample_rate: SAMPLE_RATE,
        bits_per_sample: 32,
        sample_format: SampleFormat::Float,
    };
    let frames = 2400;
    let mut dry = WavWriter::create(
        &source,
        WavSpec {
            bits_per_sample: 24,
            sample_format: SampleFormat::Int,
            ..spec
        },
    )
    .unwrap();
    let mut wet_bytes = Vec::new();
    let mut wet = WavWriter::new(Cursor::new(&mut wet_bytes), spec).unwrap();
    for _ in 0..frames {
        dry.write_sample(1_i32 << 21).unwrap();
        dry.write_sample(-1_i32 << 21).unwrap();
        wet.write_sample(-0.5_f32).unwrap();
        wet.write_sample(0.5_f32).unwrap();
    }
    dry.finalize().unwrap();
    wet.finalize().unwrap();
    let hash = sha256(&std::fs::read(&source).unwrap());
    let (result, edges) = blend(&source, &hash, &wet_bytes, frames).unwrap();
    let samples = WavReader::new(Cursor::new(result))
        .unwrap()
        .samples::<f32>()
        .collect::<hound::Result<Vec<_>>>()
        .unwrap();
    assert_eq!(edges, 720);
    assert_eq!(samples.len(), frames as usize * 2);
    assert_eq!(&samples[..2], &[0.25, -0.25]);
    assert_eq!(&samples[edges as usize * 2..][..2], &[-0.5, 0.5]);
    assert_eq!(&samples[samples.len() - 2..], &[0.25, -0.25]);
    assert_eq!(samples[edges as usize], -0.125);
    assert!(blend(&source, "wrong hash", &wet_bytes, frames).is_err());
}
