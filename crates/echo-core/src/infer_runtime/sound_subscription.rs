//! The explicitly selected cloud Sound route. No local audio or other project
//! data is passed upstream. The official SDK validates the original pair.
use super::{InferRuntimeConfig, InferRuntimeError, RuntimeProvenance};
use infer_runtime_client::{
    SOUND_SUBSCRIPTION_CAPABILITY, SOUND_SUBSCRIPTION_DEPLOYMENT, SOUND_SUBSCRIPTION_INTENT,
    SOUND_SUBSCRIPTION_SPEECH_INTENT, SoundSpeechSegment, SoundSubscriptionKind,
    SoundSubscriptionRequest, SoundSubscriptionResponse, SoundSubscriptionSpeechRequest,
    SoundVoiceProfile,
};
use serde_json::Value;
use std::collections::BTreeMap;

pub(crate) struct SubscriptionOutput {
    pub(crate) response: SoundSubscriptionResponse,
    pub(crate) provenance: RuntimeProvenance,
    pub(crate) request: Value,
}

pub(crate) fn voices(
    config: InferRuntimeConfig,
) -> Result<Vec<SoundVoiceProfile>, InferRuntimeError> {
    let client = super::build_sdk_client(config)?;
    super::SdkTransport::run(client.sound_voice_catalog())
}

pub(crate) fn sound(
    config: InferRuntimeConfig,
    spec: &crate::SoundMaterialSpec,
) -> Result<SubscriptionOutput, InferRuntimeError> {
    let mut prompt = spec.normalized_prompt();
    let kind = if spec.model.is_music() {
        prompt.push_str(" Instrumental music only. No vocals, singing or speech.");
        SoundSubscriptionKind::Music
    } else if spec.ambience {
        SoundSubscriptionKind::Ambience
    } else {
        SoundSubscriptionKind::SoundEffect
    };
    let request = SoundSubscriptionRequest {
        kind,
        prompt,
        duration_seconds: f64::from(spec.duration_seconds),
        seed: Some(u64::from(spec.seed)),
        metadata: metadata(),
    };
    let client = super::build_sdk_client(config)?;
    let response = super::SdkTransport::run(client.generate_sound_subscription(&request))?;
    verified(
        response,
        SOUND_SUBSCRIPTION_INTENT,
        serde_json::json!({
            "model":SOUND_SUBSCRIPTION_INTENT, "model_choice":spec.model.choice(),
            "duration_seconds":spec.duration_seconds, "seed":spec.seed, "prompt":request.prompt
        }),
    )
}

pub(crate) fn speech(
    config: InferRuntimeConfig,
    text: &str,
    voice_id: &str,
) -> Result<SubscriptionOutput, InferRuntimeError> {
    let duration = estimated_duration(text);
    let request = SoundSubscriptionSpeechRequest {
        voice_id: voice_id.into(),
        prompt: "Natural, clear conversational speech, with a dry close microphone. Read only the transcript.".into(),
        language: None,
        duration_seconds: duration,
        seed: None,
        transcript: vec![SoundSpeechSegment { start: 0.2, end: ((duration - 0.4) * 10.0).round() / 10.0, text: text.into() }],
        metadata: metadata(),
    };
    let client = super::build_sdk_client(config)?;
    let response = super::SdkTransport::run(client.synthesize_sound_subscription(&request))?;
    let result = serde_json::json!({
        "model":SOUND_SUBSCRIPTION_SPEECH_INTENT,"model_choice":"openai_sound_subscription",
        "duration_seconds":duration,"input":text,"voice_id":voice_id,"seed":response.seed
    });
    verified(response, SOUND_SUBSCRIPTION_SPEECH_INTENT, result)
}

fn metadata() -> BTreeMap<String, String> {
    let mut metadata = super::default_background_constraints();
    metadata.extend([
        ("infer.placement".into(), "cloud_only".into()),
        ("infer.prefer".into(), "cloud".into()),
        ("infer.offline_required".into(), "false".into()),
        ("infer.provider_access_class".into(), "subscription".into()),
        (
            "infer.deployment_ids".into(),
            SOUND_SUBSCRIPTION_DEPLOYMENT.into(),
        ),
    ]);
    metadata
}

fn verified(
    response: SoundSubscriptionResponse,
    intent: &str,
    request: Value,
) -> Result<SubscriptionOutput, InferRuntimeError> {
    let job =
        super::validate_succeeded_job(response.job.clone(), intent, SOUND_SUBSCRIPTION_CAPABILITY)?;
    let constraints = &job.constraints;
    if job.deployment != SOUND_SUBSCRIPTION_DEPLOYMENT
        || job.placement != "cloud"
        || job.policy != "local-first"
        || job.priority != "background"
        || constraints.placement.as_deref() != Some("cloud_only")
        || constraints.prefer.as_deref() != Some("cloud")
        || constraints.provider_access_class.as_deref() != Some("subscription")
        || constraints.offline_required != Some(false)
        || constraints.fallback.as_deref() != Some("none")
        || constraints.max_cost_usd != Some(0.0)
        || constraints.latency.as_deref() != Some("throughput")
        || job.attempts.len() != 1
        || !job.attempts.first().is_some_and(|a| {
            a.trigger == "initial"
                && a.outcome == "succeeded"
                && a.deployment == job.deployment
                && a.provider == job.provider
        })
    {
        return Err(super::protocol(
            "inconsistent_sound_subscription_constraints",
        ));
    }
    Ok(SubscriptionOutput {
        response,
        provenance: RuntimeProvenance {
            contract_version: super::EXPECTED_CONTRACT_VERSION.into(),
            job,
        },
        request,
    })
}

fn estimated_duration(text: &str) -> f64 {
    let asian = |c: char| matches!(c, '\u{3040}'..='\u{30ff}' | '\u{3400}'..='\u{9fff}' | '\u{ac00}'..='\u{d7af}');
    let asian_count = text.chars().filter(|c| asian(*c)).count();
    let other_count = text
        .chars()
        .filter(|c| c.is_alphanumeric() && !asian(*c))
        .count();
    let words = text
        .split_whitespace()
        .filter(|s| s.chars().any(|c| c.is_alphanumeric() && !asian(c)))
        .count();
    ((asian_count as f64 / 4.0 + (words as f64 / 2.5).max(other_count as f64 / 13.0) + 1.2)
        .clamp(3.0, 120.0)
        * 10.0)
        .ceil()
        / 10.0
}

#[cfg(test)]
mod tests;
