use super::*;

#[test]
fn every_advertised_profile_uses_the_native_validator_and_readiness() {
    let contract = capabilities();
    for row in contract["formats"].as_array().unwrap() {
        for rate in row["sample_rates"].as_array().unwrap() {
            for channels in [1, 2] {
                let value = json!({"format":row["format"],"sample_rate":rate,"channels":channels});
                let profile: DeliveryProfile = serde_json::from_value(value).unwrap();
                profile.validate(false).unwrap();
                assert_eq!(
                    profile.validate(true).is_ok(),
                    row["encoder_available"] == true
                );
            }
        }
    }
    let default: DeliveryProfile = serde_json::from_value(json!({"format":"wav_pcm24"})).unwrap();
    assert_eq!(serde_json::to_value(default).unwrap(), contract["default"]);
}

#[test]
fn unsupported_and_ignored_delivery_options_are_rejected() {
    for value in [
        json!({"format":"mp3","sample_rate":96000}),
        json!({"format":"wav_pcm24","sample_rate":24000}),
        json!({"format":"aac_m4a","bitrate_kbps":64}),
        json!({"format":"flac24","channels":3}),
        json!({"format":"wav_pcm16","bitrate_kbps":192}),
    ] {
        let profile: DeliveryProfile = serde_json::from_value(value.clone()).unwrap();
        assert!(profile.validate(false).is_err(), "{value}");
    }
    for raw in [
        r#"{"format":"unknown"}"#,
        r#"{"format":"wav_pcm24","sample_rate":48000.0}"#,
        r#"{"format":"mp3","channels":2,"channels":1}"#,
        r#"{"format":"flac24","bit_depth":16}"#,
    ] {
        assert!(
            serde_json::from_str::<DeliveryProfile>(raw).is_err(),
            "{raw}"
        );
    }
}

#[test]
fn publication_probe_requires_real_precision_and_bounded_lossy_padding() {
    let mut probe = echo_bridge::AudioProbe {
        has_audio: true,
        codec_name: "pcm_s16le".into(),
        container_format: "wav".into(),
        sample_rate: 48000,
        channel_count: 2,
        bit_depth: 16,
        duration_millis: 1000,
        recorded_at_millis: 0,
        metadata: vec![],
    };
    assert!(!DeliveryProfile::default().matches_probe(&probe, 48000));
    probe.codec_name = "pcm_s24le".into();
    probe.bit_depth = 24;
    assert!(DeliveryProfile::default().matches_probe(&probe, 48000));
    probe.bit_depth = 16;
    assert!(!DeliveryProfile::default().matches_probe(&probe, 48000));
    for (format, codec, container) in [
        (DeliveryFormat::Mp3, "mp3", "mp3"),
        (DeliveryFormat::AacM4a, "aac", "mov,mp4,m4a,3gp,3g2,mj2"),
    ] {
        let profile = DeliveryProfile {
            format,
            ..DeliveryProfile::default()
        };
        probe.codec_name = codec.into();
        probe.container_format = container.into();
        probe.bit_depth = 0;
        probe.duration_millis = 1040;
        assert!(profile.matches_probe(&probe, 48000));
        probe.duration_millis = 2000;
        assert!(!profile.matches_probe(&probe, 48000));
        probe.duration_millis = 1040;
        probe.sample_rate = 44100;
        assert!(!profile.matches_probe(&probe, 48000));
        probe.sample_rate = 48000;
    }
}
