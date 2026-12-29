//! Wave's per-project conversation. A model can inspect and stage a proposal;
//! only Wave's native edit owners may apply it.
mod agy;
mod agy_tools;
mod draft;
mod runtime;
mod session;
mod store;

use draft::{Context, Draft};
use runtime::Provider;
use serde::Deserialize;
use serde_json::{Value, json};
use std::{
    path::{Path, PathBuf},
    sync::{
        Mutex,
        atomic::{AtomicBool, Ordering},
    },
    time::Duration,
};
use store::Exchange;

// This owns only transport and history. No model tool receives the catalog path
// or calls the editing/persistence commands.
pub struct WaveAssistant {
    catalog: PathBuf,
    live: Mutex<Option<Live>>,
    busy: AtomicBool,
    cancelled: AtomicBool,
    runtime: tokio::runtime::Runtime,
}

struct Live {
    provider: Provider,
    executable: PathBuf,
    model: String,
    effort: String,
    conversation_id: String,
    connection: Connection,
}

enum Connection {
    Codex(session::Connection, String),
    Agy(agy::Connection),
}

impl Connection {
    async fn open(
        provider: Provider,
        executable: &Path,
        project: &Path,
        model: &str,
        effort: &str,
    ) -> Result<Self, String> {
        match provider {
            Provider::Codex => {
                let mut connection = session::Connection::open(executable).await?;
                let id = connection.start_thread(model, effort).await?;
                Ok(Self::Codex(connection, id))
            }
            Provider::Agy => Ok(Self::Agy(
                agy::Connection::open(executable, project, model, effort).await?,
            )),
        }
    }
    async fn turn(
        &mut self,
        model: &str,
        effort: &str,
        input: String,
        draft: &mut Draft,
    ) -> Result<session::TurnReply, String> {
        match self {
            Self::Codex(connection, id) => {
                session::turn(
                    &mut connection.session,
                    id,
                    model,
                    effort,
                    input,
                    draft,
                    |_| {},
                )
                .await
            }
            Self::Agy(connection) => connection.turn(model, input, draft, |_| {}).await,
        }
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Request {
    provider: Provider,
    executable: Option<String>,
    model: String,
    effort: String,
    message: String,
    context: Context,
}

struct Busy<'a>(&'a AtomicBool);
impl Drop for Busy<'_> {
    fn drop(&mut self) {
        self.0.store(false, Ordering::Release);
    }
}

impl WaveAssistant {
    fn new(catalog: &str) -> Result<Box<Self>, String> {
        let catalog = Path::new(catalog)
            .canonicalize()
            .map_err(|_| "conversation_storage")?;
        store::verify(&catalog)?;
        Ok(Box::new(Self {
            catalog,
            live: Mutex::new(None),
            busy: AtomicBool::new(false),
            cancelled: AtomicBool::new(false),
            runtime: tokio::runtime::Builder::new_multi_thread()
                .worker_threads(2)
                .enable_all()
                .build()
                .map_err(|_| "assistant_unavailable")?,
        }))
    }

    fn begin(&self) -> Result<Busy<'_>, String> {
        if self.busy.swap(true, Ordering::AcqRel) {
            return Err("conversation_busy".into());
        }
        self.cancelled.store(false, Ordering::Release);
        Ok(Busy(&self.busy))
    }
    fn history(&self) -> Result<String, String> {
        serde_json::to_string(&store::read(&self.catalog)?)
            .map_err(|_| "conversation_storage".into())
    }
    fn new_conversation(&self) -> Result<String, String> {
        let _busy = self.begin()?;
        *self.live.lock().map_err(|_| "conversation_busy")? = None;
        let mut history = store::read(&self.catalog)?;
        history.conversation_id = uuid::Uuid::now_v7().to_string();
        // Retain earlier exchanges for inspection; only current-conversation turns are replayed.
        store::write(&self.catalog, &history)?;
        self.history()
    }
    fn validate(&self, id: &str, context: &str) -> Result<(), String> {
        let _busy = self.begin()?;
        if context.len() > 768 * 1024 {
            return Err("conversation_context_too_large".into());
        }
        let current: Context =
            serde_json::from_str(context).map_err(|_| "invalid_editor_operation")?;
        let history = store::read(&self.catalog)?;
        let proposal = history
            .exchanges
            .iter()
            .find(|exchange| {
                exchange.id == id
                    && exchange.status == "completed"
                    && exchange.resolution.is_empty()
            })
            .and_then(|exchange| exchange.proposal.as_ref())
            .ok_or("invalid_editor_operation")?;
        // Re-lint durable history, since a portable project may have been
        // loaded from disk or produced by an earlier version.
        let mut draft = Draft::new(current)?;
        for edit in &proposal.edits {
            draft.execute(
                "wave_stage_edit",
                serde_json::to_value(edit).map_err(|_| "invalid_editor_operation")?,
            )?;
        }
        if let Some(action) = proposal.action {
            let mut args = json!({"action":action});
            if let Some(text) = &proposal.action_text {
                args["text"] = json!(text);
            }
            if let Some(seconds) = proposal.duration_seconds {
                args["duration_seconds"] = json!(seconds);
            }
            draft.execute("wave_prepare_action", args)?;
        }
        if let Some(plan) = &proposal.timeline_plan {
            draft.execute(
                crate::timeline_plan::TOOL,
                serde_json::to_value(plan).map_err(|_| "invalid_editor_operation")?,
            )?;
        }
        if draft.proposal().as_ref() != Some(proposal) {
            return Err("invalid_editor_operation".into());
        }
        Ok(())
    }

    fn resolve(
        &self,
        id: &str,
        status: &str,
        clip_ids: &str,
        dialogue_ranges: &str,
        rough_cut_ranges: &str,
    ) -> Result<String, String> {
        let _busy = self.begin()?;
        if !matches!(status, "applied" | "dismissed" | "started") {
            return Err("invalid_editor_operation".into());
        }
        let mut history = store::read(&self.catalog)?;
        let exchange = history
            .exchanges
            .iter_mut()
            .find(|e| {
                e.id == id
                    && e.status == "completed"
                    && e.proposal
                        .as_ref()
                        .is_some_and(|proposal| status != "started" || proposal.action.is_some())
                    && e.resolution.is_empty()
            })
            .ok_or("invalid_editor_operation")?;
        let applied: Vec<String> =
            serde_json::from_str(clip_ids).map_err(|_| "invalid_editor_operation")?;
        let ranges: Vec<crate::timeline_plan::DialogueRange> =
            serde_json::from_str(dialogue_ranges).map_err(|_| "invalid_editor_operation")?;
        let dialogue = exchange
            .proposal
            .as_ref()
            .and_then(|p| p.reviewed_dialogue_targets());
        if let Some(targets) = dialogue.filter(|_| status == "applied") {
            let unique: std::collections::BTreeSet<_> = ranges.iter().cloned().collect();
            let clip_targets: std::collections::BTreeSet<_> =
                ranges.iter().map(|range| range.clip_id.as_str()).collect();
            if unique.is_empty()
                || unique.len() != ranges.len()
                || !unique.is_subset(&targets)
                || clip_targets != applied.iter().map(String::as_str).collect()
            {
                return Err("invalid_editor_operation".into());
            }
        } else if !ranges.is_empty() {
            return Err("invalid_editor_operation".into());
        }
        let batch = exchange
            .proposal
            .as_ref()
            .and_then(|p| p.reviewed_clip_targets());
        if let Some(targets) = batch.filter(|_| status == "applied") {
            let unique: std::collections::BTreeSet<_> =
                applied.iter().map(String::as_str).collect();
            if unique.is_empty() || unique.len() != applied.len() || !unique.is_subset(&targets) {
                return Err("invalid_editor_operation".into());
            }
        } else if !applied.is_empty() {
            return Err("invalid_editor_operation".into());
        }
        let cuts: Vec<draft::Range> =
            serde_json::from_str(rough_cut_ranges).map_err(|_| "invalid_editor_operation")?;
        let rough_cut = exchange
            .proposal
            .as_ref()
            .and_then(|p| p.reviewed_rough_cut_targets());
        if let Some(targets) = rough_cut.filter(|_| status == "applied") {
            let unique: std::collections::BTreeSet<_> = cuts.iter().copied().collect();
            let music_cut = exchange
                .proposal
                .as_ref()
                .is_some_and(draft::Proposal::is_music_cut);
            let valid = if music_cut {
                unique == targets
            } else {
                unique.is_subset(&targets)
            };
            if unique.is_empty() || unique.len() != cuts.len() || !valid {
                return Err("invalid_editor_operation".into());
            }
        } else if !cuts.is_empty() {
            return Err("invalid_editor_operation".into());
        }
        exchange.applied_clip_ids = applied;
        exchange.applied_dialogue_ranges = ranges;
        exchange.applied_rough_cut_ranges = cuts;
        exchange.resolution = status.to_owned();
        store::write(&self.catalog, &history)?;
        self.history()
    }
    fn cancel(&self) {
        self.cancelled.store(true, Ordering::Release);
    }
    fn models(&self, provider: &str, executable: &str) -> Result<String, String> {
        let _busy = self.begin()?;
        let provider = match provider {
            "codex" => Provider::Codex,
            "agy" => Provider::Agy,
            _ => return Err("provider_unavailable".into()),
        };
        self.runtime.block_on(async{
            let mut check=tokio::time::interval(Duration::from_millis(80));
            let output=tokio::select! {
                biased;
                ()=async{loop{check.tick().await;if self.cancelled.load(Ordering::Acquire){break;}}}=>return Err("conversation_cancelled".into()),
                result=tokio::time::timeout(Duration::from_secs(60),async{
                    let runtime=runtime::resolve(provider,Some(executable)).await?;
                    let models=match provider{Provider::Codex=>session::catalog(&runtime.path).await?,Provider::Agy=>agy::catalog(&runtime.path).await?};
                    Ok::<_,String>(runtime::Catalog{executable:runtime.path.to_string_lossy().into_owned(),version:runtime.version,models})
                })=>result.map_err(|_|"provider_timeout")??,
            };
            serde_json::to_string(&output).map_err(|_|"provider_unavailable".into())
        })
    }
    fn send(&self, request: &str) -> Result<String, String> {
        let _busy = self.begin()?;
        if request.len() > 768 * 1024 {
            return Err("conversation_context_too_large".into());
        }
        let request: Request =
            serde_json::from_str(request).map_err(|_| "invalid_editor_operation")?;
        if request.message.trim().is_empty()
            || request.message.len() > 16 * 1024
            || request.model.len() > 128
            || request.effort.len() > 32
        {
            return Err("invalid_editor_operation".into());
        }
        let music_only = request.context.scope == "music";
        let mut draft = Draft::new(request.context)?;
        let mut history = store::read(&self.catalog)?;
        let previous = if music_only {
            json!([])
        } else {
            store::recent_context(&history)
        };
        let id = uuid::Uuid::now_v7().to_string();
        history.exchanges.push(Exchange {
            id: id.clone(),
            conversation_id: history.conversation_id.clone(),
            user: request.message.clone(),
            provider: request.provider,
            model: request.model.clone(),
            effort: request.effort.clone(),
            status: "running".into(),
            reply: String::new(),
            error: String::new(),
            proposal: None,
            resolution: String::new(),
            applied_clip_ids: Vec::new(),
            applied_dialogue_ranges: Vec::new(),
            applied_rough_cut_ranges: Vec::new(),
            turn_id: String::new(),
        });
        store::write(&self.catalog, &history)?;
        let mut live = self.live.lock().map_err(|_| "conversation_busy")?;
        // A focused music turn gets its own provider conversation. The sidebar
        // keeps its local history while the score projection stays self-contained.
        if music_only {
            *live = None;
        }
        let result=self.runtime.block_on(async{
            let mut check=tokio::time::interval(Duration::from_millis(80));
            tokio::select! {
                biased;
                ()=async{loop{check.tick().await;if self.cancelled.load(Ordering::Acquire){break;}}}=>Err("conversation_cancelled".into()),
                result=tokio::time::timeout(Duration::from_secs(300),self.run(&request.provider,request.executable.as_deref(),&request.model,&request.effort,&history.conversation_id,&request.message,&previous,&mut draft,&mut live))=>result.map_err(|_|"provider_timeout".to_owned()).and_then(std::convert::identity),
            }
        });
        if music_only {
            *live = None;
        }
        let mut history = store::read(&self.catalog)?;
        let exchange = history
            .exchanges
            .iter_mut()
            .find(|e| e.id == id)
            .ok_or("conversation_storage")?;
        match result {
            Ok(result) => {
                exchange.reply = result.reply;
                exchange.turn_id = result.turn_id;
                exchange.proposal = draft.proposal();
                exchange.status = "completed".into();
            }
            Err(error) => {
                *live = None;
                exchange.status = "failed".into();
                exchange.error = error;
            }
        }
        store::write(&self.catalog, &history)?;
        self.history()
    }
    #[allow(clippy::too_many_arguments)]
    async fn run(
        &self,
        provider: &Provider,
        executable: Option<&str>,
        model: &str,
        effort: &str,
        conversation_id: &str,
        message: &str,
        previous: &Value,
        draft: &mut Draft,
        live: &mut Option<Live>,
    ) -> Result<session::TurnReply, String> {
        let resolved = runtime::resolve(*provider, executable).await?;
        let reuse = live.as_ref().is_some_and(|l| {
            l.provider == *provider
                && l.executable == resolved.path
                && l.model == model
                && l.effort == effort
                && l.conversation_id == conversation_id
        });
        if !reuse {
            *live = None;
            let root = self.catalog.parent().ok_or("conversation_storage")?;
            let connection =
                Connection::open(*provider, &resolved.path, root, model, effort).await?;
            *live = Some(Live {
                provider: *provider,
                executable: resolved.path,
                model: model.into(),
                effort: effort.into(),
                conversation_id: conversation_id.into(),
                connection,
            });
        }
        let context = json!({"userMessage":message,"currentContext":draft.inspect(),"previousConversation":if reuse{Value::Null}else{previous.clone()}});
        live.as_mut()
            .ok_or_else(|| "assistant_unavailable".to_owned())?
            .connection
            .turn(model, effort, context.to_string(), draft)
            .await
    }
}

// Keep CXX wrappers small; the assistant owner above has no dependency on Qt.
pub(crate) fn wave_assistant_open(catalog: &str) -> Result<Box<WaveAssistant>, String> {
    WaveAssistant::new(catalog)
}
impl WaveAssistant {
    pub(crate) fn wave_assistant_history(&self) -> Result<String, String> {
        self.history()
    }
    pub(crate) fn wave_assistant_new(&self) -> Result<String, String> {
        self.new_conversation()
    }
    pub(crate) fn wave_assistant_models(
        &self,
        provider: &str,
        executable: &str,
    ) -> Result<String, String> {
        self.models(provider, executable)
    }
    pub(crate) fn wave_assistant_send(&self, request: &str) -> Result<String, String> {
        self.send(request)
    }
    pub(crate) fn wave_assistant_validate(&self, id: &str, context: &str) -> Result<(), String> {
        self.validate(id, context)
    }
    pub(crate) fn wave_assistant_resolve(
        &self,
        id: &str,
        status: &str,
        clip_ids: &str,
        dialogue_ranges: &str,
        rough_cut_ranges: &str,
    ) -> Result<String, String> {
        self.resolve(id, status, clip_ids, dialogue_ranges, rough_cut_ranges)
    }
    pub(crate) fn wave_assistant_cancel(&self) {
        self.cancel();
    }
}
