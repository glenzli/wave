//! Strict tool projection of the existing Original-time source-edit domain.
//! Domain and native plan owners retain validation and execution semantics.
use echo_domain::{
    EditSegment, EditSegmentState, EditTimeline, EditTimelineError, FadeCurve, FadeCurves,
};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub(super) enum SegmentState {
    Audible,
    Muted,
    Hidden,
}
impl SegmentState {
    fn domain(self) -> EditSegmentState {
        match self {
            Self::Audible => EditSegmentState::Audible,
            Self::Muted => EditSegmentState::Muted,
            Self::Hidden => EditSegmentState::Hidden,
        }
    }
}
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct SourceSegment {
    pub source_start_millis: u64,
    pub source_end_millis: u64,
    pub state: SegmentState,
    pub gain_centibels: i16,
    pub fade_in_millis: u64,
    pub fade_out_millis: u64,
    pub fade_in_curve: FadeCurve,
    pub fade_out_curve: FadeCurve,
    pub gap_after_millis: u64,
}
impl SourceSegment {
    pub(super) fn from_domain(value: &EditSegment) -> Self {
        Self {
            source_start_millis: value.source_start_millis(),
            source_end_millis: value.source_end_millis(),
            state: match value.state() {
                EditSegmentState::Audible => SegmentState::Audible,
                EditSegmentState::Muted => SegmentState::Muted,
                EditSegmentState::Hidden => SegmentState::Hidden,
            },
            gain_centibels: value.gain_centibels(),
            fade_in_millis: value.fade_in_millis(),
            fade_out_millis: value.fade_out_millis(),
            fade_in_curve: value.fade_in_curve(),
            fade_out_curve: value.fade_out_curve(),
            gap_after_millis: value.gap_after_millis(),
        }
    }
    fn domain(self) -> Result<EditSegment, EditTimelineError> {
        EditSegment::new(
            self.source_start_millis,
            self.source_end_millis,
            self.state.domain(),
            self.gain_centibels,
            self.fade_in_millis,
            self.fade_out_millis,
            FadeCurves::new(self.fade_in_curve, self.fade_out_curve),
            self.gap_after_millis,
        )
    }
    pub(super) fn native(self) -> echo_bridge::render::SourceSegment {
        echo_bridge::render::SourceSegment {
            source_start_millis: self.source_start_millis,
            source_end_millis: self.source_end_millis,
            state: self.state.domain().wire_value(),
            gain_centibels: self.gain_centibels,
            fade_in_millis: self.fade_in_millis,
            fade_out_millis: self.fade_out_millis,
            fade_in_curve: self.fade_in_curve.catalog_value() as u8,
            fade_out_curve: self.fade_out_curve.catalog_value() as u8,
            gap_after_millis: self.gap_after_millis,
        }
    }
}
pub(super) fn from_domain(value: &EditTimeline) -> Vec<SourceSegment> {
    value
        .segments()
        .iter()
        .map(SourceSegment::from_domain)
        .collect()
}
pub(super) fn domain(
    start: u64,
    end: u64,
    values: &[SourceSegment],
) -> Result<EditTimeline, EditTimelineError> {
    let segments = values
        .iter()
        .copied()
        .map(SourceSegment::domain)
        .collect::<Result<Vec<_>, _>>()?;
    EditTimeline::new(start, end, segments)
}
pub(super) fn capabilities() -> Value {
    json!({"type":"array","replacement":"complete_source_ordered_snapshot","omitted":"preserve_saved",
        "minimum_count":1,"maximum_count":echo_domain::MAX_EDIT_SEGMENTS,
        "coordinates":"absolute_original_milliseconds","coverage":"continuous_complete_effective_trim",
        "required":["source_start_millis","source_end_millis","state","gain_centibels","fade_in_millis","fade_out_millis","fade_in_curve","fade_out_curve","gap_after_millis"],
        "states":["audible","muted","hidden"],"muted":"retain_duration_zero_source_signal","hidden":"collapse_source_duration",
        "gain_range":[echo_domain::MIN_GAIN_CENTIBELS,echo_domain::MAX_GAIN_CENTIBELS],"integer_gain_units_per_decibel":100,
        "fade_curves":["linear","smooth","equal_power"],"fade_constraint":"fade_in_millis + fade_out_millis <= source_end_millis - source_start_millis",
        "gap_after_millis_range":[0,echo_domain::MAX_EDIT_GAP_MILLIS],"gaps_after_hidden_and_final":"included",
        "empty_output":"rejected","native_join_smoothing_maximum_millis":5,"unknown_or_duplicate_fields":"rejected"})
}

#[cfg(test)]
mod tests;
