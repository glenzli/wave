use super::*;

#[test]
fn cloud_route_is_explicit_and_speech_windows_fit_the_contract() {
    let request = metadata();
    assert_eq!(request["infer.placement"], "cloud_only");
    assert_eq!(request["infer.offline_required"], "false");
    assert_eq!(request["infer.fallback"], "none");
    assert_eq!(
        request["infer.deployment_ids"],
        SOUND_SUBSCRIPTION_DEPLOYMENT
    );
    assert_eq!(estimated_duration("Welcome to Wave."), 3.0);
    assert!(estimated_duration("欢迎使用 Wave。".repeat(15).as_str()) > 10.0);
    assert_eq!(estimated_duration(&"声".repeat(600)), 120.0);
}
