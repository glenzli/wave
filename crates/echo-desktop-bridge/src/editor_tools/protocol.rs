//! Version 1 of the single-source, saved-state stdio contract. No GUI drafts
//! or live desktop-session attachment are represented by these types.
use super::{delivery::DeliveryProfile, timeline::SourceSegment};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Base {
    pub session_id: String,
    pub asset_id: String,
    pub content_hash_blake3: String,
    pub adjustment_revision: i64,
    pub graph_hash_blake3: String,
}
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "command", rename_all = "snake_case", deny_unknown_fields)]
pub(super) enum Request {
    Capabilities {},
    Snapshot {},
    Validate {
        base: Base,
        gain_centibels: i16,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        trim: Option<Trim>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        fades: Option<Fades>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        low_cut_hertz: Option<u16>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        equalizer: Option<Equalizer>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        segments: Option<Vec<SourceSegment>>,
    },
    Preview {
        base: Base,
        gain_centibels: i16,
        #[serde(default = "default_timeout")]
        timeout_ms: u32,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        trim: Option<Trim>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        fades: Option<Fades>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        low_cut_hertz: Option<u16>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        equalizer: Option<Equalizer>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        segments: Option<Vec<SourceSegment>>,
    },
    Apply {
        request_key: String,
        base: Base,
        gain_centibels: i16,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        expected_graph_hash_blake3: Option<String>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        trim: Option<Trim>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        fades: Option<Fades>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        low_cut_hertz: Option<u16>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        equalizer: Option<Equalizer>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        segments: Option<Vec<SourceSegment>>,
    },
    Export {
        request_key: String,
        base: Base,
        destination: String,
        #[serde(default = "default_timeout")]
        timeout_ms: u32,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        profile: Option<DeliveryProfile>,
    },
    Handoff {
        request_key: String,
        base: Base,
        destination: String,
    },
    Quit {},
}
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Trim {
    pub start_millis: u64,
    pub end_millis: u64,
}
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Fades {
    pub in_millis: u64,
    pub out_millis: u64,
}
#[derive(Debug, Clone, Copy, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct EqualizerBand {
    pub enabled: bool,
    pub filter_kind: echo_domain::EqualizerFilterKind,
    pub frequency_hertz: u16,
    pub q_hundredths: u16,
    pub gain_centibels: i16,
}
#[derive(Debug, Clone, Copy, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Equalizer {
    pub enabled: bool,
    pub bands: [EqualizerBand; echo_domain::PARAMETRIC_EQ_BAND_COUNT],
}
impl Equalizer {
    pub(super) fn domain(self) -> echo_domain::ParametricEqualizer {
        echo_domain::ParametricEqualizer::new(self.bands.map(|b| {
            echo_domain::ParametricEqualizerBand::new(
                b.enabled,
                b.filter_kind,
                b.frequency_hertz,
                b.q_hundredths,
                b.gain_centibels,
            )
        }))
        .with_enabled(self.enabled)
    }
    pub(super) fn from_domain(value: echo_domain::ParametricEqualizer) -> Self {
        Self {
            enabled: value.enabled(),
            bands: value.bands().map(|b| EqualizerBand {
                enabled: b.enabled,
                filter_kind: b.filter_kind,
                frequency_hertz: b.frequency_hertz,
                q_hundredths: b.q_hundredths,
                gain_centibels: b.gain_centibels,
            }),
        }
    }
}
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct RenderControls {
    pub trim_start_millis: u64,
    pub trim_end_millis: u64,
    pub fade_in_millis: u64,
    pub fade_out_millis: u64,
    pub identity_timeline: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub low_cut_hertz: Option<u16>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub equalizer: Option<Equalizer>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub segments: Option<Vec<SourceSegment>>,
}
pub(super) const MAX_TIMEOUT_MS: u32 = 30000;
pub(super) const fn default_timeout() -> u32 {
    MAX_TIMEOUT_MS
}
pub(super) fn capabilities() -> Value {
    let parameter_contracts = json!({
        "base":{"type":"object","required":["session_id","asset_id","content_hash_blake3","adjustment_revision","graph_hash_blake3"],"source":"copy_complete_snapshot_base","revision_type":"nonnegative_integer"},
        "gain_centibels":{"type":"integer","minimum":echo_domain::MIN_GAIN_CENTIBELS,"maximum":echo_domain::MAX_GAIN_CENTIBELS,"unit":"centibels","meaning":"absolute_gain","integer_units_per_decibel":100,"decibel_example":{"gain_centibels":-600,"decibels":-6}},
        "trim":{"type":"object","required":["start_millis","end_millis"],"value_type":"nonnegative_integer","coordinates":"absolute_original_milliseconds","constraint":"start < end <= source_duration_millis","omitted":"preserve_saved","context":"snapshot.edit_context"},
        "fades":{"type":"object","required":["in_millis","out_millis"],"value_type":"nonnegative_integer","unit":"milliseconds","constraint":"in_millis + out_millis <= trim.end_millis - trim.start_millis","omitted":"preserve_saved","curves":"preserve_saved"},
        "low_cut_hertz":{"type":"integer","allowed":[0,{"minimum":echo_domain::MIN_LOW_CUT_HERTZ,"maximum":echo_domain::MAX_LOW_CUT_HERTZ}],"unit":"hertz","zero":"bypass","omitted":"preserve_saved"},
        "equalizer":{"type":"object","required":["enabled","bands"],"replacement":"complete_six_band_snapshot","omitted":"preserve_saved","band_count":echo_domain::PARAMETRIC_EQ_BAND_COUNT,"band_required":["enabled","filter_kind","frequency_hertz","q_hundredths","gain_centibels"],"filter_kinds":["bell","low_shelf","high_shelf","notch"],"frequency_hertz_range":[echo_domain::MIN_EQ_FREQUENCY_HERTZ,echo_domain::MAX_EQ_FREQUENCY_HERTZ],"q_hundredths_range":[echo_domain::MIN_EQ_Q_HUNDREDTHS,echo_domain::MAX_EQ_Q_HUNDREDTHS],"gain_centibels_range":[echo_domain::MIN_EQ_GAIN_CENTIBELS,echo_domain::MAX_EQ_GAIN_CENTIBELS],"integer_gain_units_per_decibel":100,"integer_q_units_per_q":100,"disabled_parameters":"still_validated","unknown_or_duplicate_fields":"rejected"},
        "segments":super::timeline::capabilities(),
        "request_key":{"type":"string","pattern":"^[A-Za-z0-9_-]{1,96}$","retry":"same_session_and_exact_request"},
        "timeout_ms":{"type":"integer","minimum":1,"maximum":MAX_TIMEOUT_MS,"default":default_timeout(),"scope":"cooperative_render_deadline"},
        "expected_graph_hash_blake3":{"type":"string","pattern":"^[0-9a-f]{64}$","source":"validate_or_preview.proposed_graph_hash_blake3","omitted":"legacy_apply_without_review_guard"},
        "destination":{"type":"string","path":"absolute_new_file_matching_profile_extension","overwrite":false},
        "profile":{"type":"object","required":["format"],"optional":["sample_rate","channels","bitrate_kbps"],"defaults":{"sample_rate":48000,"channels":2,"lossy_bitrate_kbps":192},"scope":"export_only","precision":"derived_from_format","omitted":"legacy_wav_pcm24_48000_stereo","unknown_or_duplicate_fields":"rejected","allowed_profiles":"delivery.formats"}
    });
    let command_contracts = json!({
        "capabilities":{"required":["command"],"optional":[],"effect":"read_only"},
        "snapshot":{"required":["command"],"optional":[],"effect":"read_only"},
        "validate":{"required":["command","base","gain_centibels"],"optional":["trim","fades","low_cut_hertz","equalizer","segments"],"effect":"read_only","render_checked":false},
        "preview":{"required":["command","base","gain_centibels"],"optional":["trim","fades","low_cut_hertz","equalizer","segments","timeout_ms"],"effect":"rebuildable_audio_cache","authored_revision_appended":false},
        "apply":{"required":["command","request_key","base","gain_centibels"],"optional":["trim","fades","low_cut_hertz","equalizer","segments","expected_graph_hash_blake3"],"effect":"saved_revision_and_receipt","render_checked":false},
        "export":{"required":["command","request_key","base","destination"],"optional":["timeout_ms","profile"],"effect":"new_audio_file_and_receipt"},
        "handoff":{"required":["command","request_key","base","destination"],"optional":[],"effect":"new_echo_project_and_receipt"},
        "quit":{"required":["command"],"optional":[],"effect":"close_process_preserve_session"}
    });
    json!({"schema_version":1,"ok":true,"command":"capabilities","operations":["snapshot","validate","preview","apply","export","handoff","quit"],
        "operation_scope":"single_source_gain_trim_fades_low_cut_equalizer_segments","optional_edit_fields":["trim","fades","low_cut_hertz","equalizer","segments"],"trim_coordinates":"absolute_original_milliseconds","fade_unit":"milliseconds","fade_curves":"preserve_saved","trim_timeline_scope":"source_ordered_segments","gain_unit":"centibels","gain_range":[echo_domain::MIN_GAIN_CENTIBELS,echo_domain::MAX_GAIN_CENTIBELS],
        "session_owner":"exclusive_tool_process","project_input":"pinned_saved_single_source_project","project_input_identity":"blake3_exact_file_bytes","project_input_adoption":"new_tool_session","state_scope":"saved_private_session","gui_drafts":"unavailable","resume_storage":"quiescent_rollback_journal","hot_journal_recovery":"unsupported",
        "idempotency":"durable_request_key_and_canonical_request_hash","export_policy":"new_file_only","handoff_policy":"independent_saved_project_copy_new_file_only","handoff_cancellation":"not_supported",
        "render_spec":{"format":"wav_pcm24","sample_rate":48000,"channels":2},"delivery":super::delivery::capabilities(),
        "cancellation":"per_render_deadline","timeout_ms_range":[1,MAX_TIMEOUT_MS],"transport":"ordered_json_lines","max_request_bytes":65536,
        "discovery_arguments":["--editor-stdio","--capabilities"],"discovery_creates_session":false,
        "parameter_contracts":parameter_contracts, "command_contracts":command_contracts,"unknown_or_duplicate_request_fields":"rejected"})
}
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct AudioEvidence {
    pub sample_rate: u32,
    pub channel_count: u32,
    pub bit_depth: u16,
    pub frame_count: u64,
    pub size_bytes: u64,
    pub integrated_lufs: f32,
    pub true_peak_dbtp: f32,
    pub source_disclosure_comment: String,
}
#[derive(Debug, Clone, Serialize, Deserialize)]
pub(super) struct RenderJob {
    pub base: Base,
    pub source_path: String,
    pub destination: String,
    pub gain_centibels: i16,
    pub timeout_ms: u32,
    pub request_key: Option<String>,
    pub request_hash: String,
    pub source_disclosure_comment: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub controls: Option<RenderControls>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub profile: Option<DeliveryProfile>,
}
#[derive(Debug, Clone, Serialize, Deserialize)]
pub(super) struct PendingExport {
    pub job: RenderJob,
    pub candidate_path: String,
    pub candidate_hash_blake3: String,
    pub evidence: AudioEvidence,
}
pub(super) fn error(code: &str, message: impl std::fmt::Display) -> Value {
    json!({"schema_version":1,"ok":false,"error":{"code":code,"message":message.to_string()}})
}
