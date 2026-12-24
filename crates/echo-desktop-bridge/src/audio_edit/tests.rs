use super::*;
#[test]
fn bounded_edit_requests_require_supported_kinds_and_ranges() {
    let mut request = Request {
        kind: "denoise".into(),
        asset_id: AssetId::new(),
        adjustment_revision: 0,
        start_ms: 1000,
        end_ms: 3000,
        target: None,
    };
    assert_eq!(request.duration().unwrap(), 2000);
    request.end_ms = 61001;
    assert!(request.duration().is_err());
    request.end_ms = 3000;
    request.kind = "unknown".into();
    assert!(request.duration().is_err());
}
