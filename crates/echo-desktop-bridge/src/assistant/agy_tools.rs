//! Private ACP-to-MCP bridge. Adapts Storybook Co-Editor's MIT session grant
//! and loopback host pattern. The registered operations only stage Wave drafts.
use super::draft;
use axum::{
    Router,
    body::Body,
    extract::State,
    http::{
        Request, StatusCode,
        header::{AUTHORIZATION, ORIGIN},
    },
    middleware::{self, Next},
    response::{IntoResponse, Response},
};
use rmcp::{
    ErrorData as McpError, RoleServer, ServerHandler,
    model::{
        CallToolRequestParams, CallToolResult, ContentBlock, ListToolsResult,
        PaginatedRequestParams, ServerCapabilities, ServerInfo, Tool,
    },
    service::RequestContext,
    transport::streamable_http_server::{
        StreamableHttpServerConfig, StreamableHttpService, session::local::LocalSessionManager,
    },
};
use serde_json::{Value, json};
use std::{
    collections::{HashMap, HashSet, VecDeque},
    fs,
    io::Read,
    path::{Component, Path, PathBuf},
    sync::{Arc, Mutex},
    time::Duration,
};
use tokio::{
    net::TcpListener,
    sync::{mpsc, oneshot, watch},
    task::JoinHandle,
};

pub const SERVER: &str = "wave_editor";
pub const TOOL_LIMIT: usize = 32;
pub const REPLY_LIMIT: usize = 512 * 1024;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Invocation {
    pub name: String,
    pub arguments: Value,
}

pub fn valid_token(value: &str) -> bool {
    !value.is_empty() && value.len() <= 512 && !value.chars().any(char::is_control)
}

pub fn invocation(value: &Value) -> Option<Invocation> {
    if value["name"] != "call_mcp_tool" {
        return None;
    }
    let input = &value["rawInput"];
    let name = input["ToolName"]
        .as_str()
        .filter(|s| draft::known_tool(s))?;
    if input["ServerName"] != SERVER || !input["Arguments"].is_object() {
        return None;
    }
    Some(Invocation {
        name: name.into(),
        arguments: input["Arguments"].clone(),
    })
}

#[derive(Clone, Copy, PartialEq, Eq)]
struct OutputDigest {
    length: u64,
    hash: blake3::Hash,
}

impl OutputDigest {
    fn new(bytes: &[u8]) -> Self {
        Self {
            length: bytes.len() as u64,
            hash: blake3::hash(bytes),
        }
    }
}

fn lexical_path(path: &Path) -> Option<PathBuf> {
    if !path.is_absolute() {
        return None;
    }
    let mut result = PathBuf::new();
    for part in path.components() {
        match part {
            Component::CurDir => (),
            Component::ParentDir => {
                if !result.pop() {
                    return None;
                }
            }
            _ => result.push(part.as_os_str()),
        }
    }
    Some(result)
}

// ACP may spill a large MCP response into its own output.txt. Adapt Storybook's
// verified read boundary: only admit exact bytes delivered by a completed Wave
// tool in this turn, from the current session's own artifact directory.
fn spill_invocation(
    tool: &Value,
    work: &Path,
    data: &Path,
    session: &str,
    evidence: &[OutputDigest],
) -> Option<Invocation> {
    if tool["name"] != "read_file"
        || tool["kind"] != "read"
        || !valid_token(session)
        || session.contains(['/', '\\'])
        || matches!(session, "." | "..")
        || evidence.is_empty()
    {
        return None;
    }
    let args = tool["rawInput"].as_object()?;
    if args.keys().any(|key| {
        !matches!(
            key.as_str(),
            "Path" | "StartLine" | "EndLine" | "ByteOffset"
        )
    }) {
        return None;
    }
    let supplied = args.get("Path")?.as_str()?;
    if supplied.is_empty() || supplied.len() > 4096 || supplied.chars().any(char::is_control) {
        return None;
    }
    let candidate = work.canonicalize().ok()?.join(supplied);
    let canonical = candidate.canonicalize().ok()?;
    if lexical_path(&candidate)? != canonical
        || !fs::symlink_metadata(&candidate).ok()?.file_type().is_file()
    {
        return None;
    }
    let mut steps = data.canonicalize().ok()?;
    for directory in [
        "antigravity-cli",
        "brain",
        session,
        ".system_generated",
        "steps",
    ] {
        steps.push(directory);
        if !fs::symlink_metadata(&steps).ok()?.file_type().is_dir() {
            return None;
        }
    }
    let mut relative = canonical.strip_prefix(&steps).ok()?.components();
    let Component::Normal(step) = relative.next()? else {
        return None;
    };
    let step_name = step.to_str()?;
    if step_name.is_empty()
        || step_name.len() > 16
        || !step_name.bytes().all(|byte| byte.is_ascii_digit())
        || relative.next()? != Component::Normal(std::ffi::OsStr::new("output.txt"))
        || relative.next().is_some()
        || !fs::symlink_metadata(steps.join(step))
            .ok()?
            .file_type()
            .is_dir()
    {
        return None;
    }
    let length = fs::symlink_metadata(&canonical).ok()?.len();
    if length > REPLY_LIMIT as u64 || !evidence.iter().any(|digest| digest.length == length) {
        return None;
    }
    for key in ["StartLine", "EndLine"] {
        if args.get(key).is_some_and(|value| {
            value
                .as_u64()
                .is_none_or(|line| line == 0 || line > length + 1)
        }) {
            return None;
        }
    }
    if let (Some(start), Some(end)) = (
        args.get("StartLine").and_then(Value::as_u64),
        args.get("EndLine").and_then(Value::as_u64),
    ) && start > end
    {
        return None;
    }
    if args
        .get("ByteOffset")
        .is_some_and(|value| value.as_u64().is_none_or(|offset| offset > length))
    {
        return None;
    }
    let mut bytes = Vec::new();
    fs::File::open(&canonical)
        .ok()?
        .take(length + 1)
        .read_to_end(&mut bytes)
        .ok()?;
    if bytes.len() as u64 != length || !evidence.contains(&OutputDigest::new(&bytes)) {
        return None;
    }
    Some(Invocation {
        name: "read_file".into(),
        arguments: Value::Object(args.clone()),
    })
}

pub struct Dispatch {
    pub call_id: String,
    pub invocation: Invocation,
    pub response: oneshot::Sender<Result<Value, String>>,
}
struct Turn {
    id: uuid::Uuid,
    session: String,
    sender: mpsc::Sender<Dispatch>,
    grants: Vec<(String, Invocation)>,
}
#[derive(Default)]
struct GateState {
    active: Option<Turn>,
    tokens: VecDeque<String>,
}
type Gate = Arc<Mutex<GateState>>;

pub struct Guard {
    gate: Gate,
    id: uuid::Uuid,
}
impl Guard {
    pub fn grant(&self, id: String, invocation: Invocation) -> Result<(), String> {
        let mut state = self.gate.lock().map_err(|_| "agy_protocol")?;
        let turn = state
            .active
            .as_mut()
            .filter(|turn| turn.id == self.id)
            .ok_or("agy_protocol")?;
        if turn.grants.len() >= TOOL_LIMIT || turn.grants.iter().any(|(key, _)| key == &id) {
            return Err("agy_tool_blocked".into());
        }
        turn.grants.push((id, invocation));
        Ok(())
    }
    pub fn pending(&self) -> bool {
        self.gate
            .lock()
            .ok()
            .and_then(|state| {
                state
                    .active
                    .as_ref()
                    .filter(|turn| turn.id == self.id)
                    .map(|turn| !turn.grants.is_empty())
            })
            .unwrap_or(true)
    }
}
impl Drop for Guard {
    fn drop(&mut self) {
        if let Ok(mut gate) = self.gate.lock()
            && gate.active.as_ref().is_some_and(|turn| turn.id == self.id)
        {
            gate.active = None;
        }
    }
}

fn admit(
    gate: &Gate,
    session: Option<&str>,
    root: Option<&str>,
    token: Option<&str>,
    invocation: Invocation,
) -> Result<oneshot::Receiver<Result<Value, String>>, String> {
    let token = token
        .filter(|value| valid_token(value))
        .ok_or("agy_tool_blocked")?;
    let mut state = gate.lock().map_err(|_| "agy_protocol")?;
    if state.tokens.iter().any(|used| used == token) {
        return Err("agy_tool_blocked".into());
    }
    let turn = state.active.as_mut().ok_or("agy_tool_blocked")?;
    if session != Some(turn.session.as_str()) || root != session {
        return Err("agy_tool_blocked".into());
    }
    let index = turn
        .grants
        .iter()
        .position(|(_, expected)| expected == &invocation)
        .ok_or("agy_tool_blocked")?;
    let (call_id, invocation) = turn.grants.remove(index);
    let (send, receive) = oneshot::channel();
    turn.sender
        .try_send(Dispatch {
            call_id,
            invocation,
            response: send,
        })
        .map_err(|_| "agy_tool_blocked")?;
    state.tokens.push_back(token.into());
    while state.tokens.len() > 256 {
        state.tokens.pop_front();
    }
    Ok(receive)
}

#[derive(Clone)]
struct Handler {
    tools: Arc<Vec<Tool>>,
    gate: Gate,
    listed: watch::Sender<bool>,
}
impl ServerHandler for Handler {
    fn get_info(&self) -> ServerInfo {
        ServerInfo::new(ServerCapabilities::builder().enable_tools().build()).with_instructions("Reviewable, local Wave draft operations only. Use existing identities from the current project context.")
    }
    async fn list_tools(
        &self,
        _: Option<PaginatedRequestParams>,
        _: RequestContext<RoleServer>,
    ) -> Result<ListToolsResult, McpError> {
        self.listed.send_replace(true);
        Ok(ListToolsResult::with_all_items(self.tools.as_ref().clone()))
    }
    async fn call_tool(
        &self,
        request: CallToolRequestParams,
        context: RequestContext<RoleServer>,
    ) -> Result<CallToolResult, McpError> {
        let reject = |code: &str| {
            CallToolResult::error(vec![ContentBlock::text(json!({"error":code}).to_string())])
        };
        if request.task.is_some() {
            return Ok(reject("agy_tool_blocked"));
        }
        let meta = &context.meta.0;
        let receiver = match admit(
            &self.gate,
            meta.get("antigravity.google/conversation_id")
                .and_then(Value::as_str),
            meta.get("antigravity.google/root_conversation_id")
                .and_then(Value::as_str),
            meta.get("progressToken").and_then(Value::as_str),
            Invocation {
                name: request.name.into_owned(),
                arguments: Value::Object(request.arguments.unwrap_or_default()),
            },
        ) {
            Ok(value) => value,
            Err(error) => return Ok(reject(&error)),
        };
        let response = tokio::select! {biased;_=context.ct.cancelled()=>Err("conversation_cancelled".into()),value=receiver=>value.unwrap_or_else(|_|Err("conversation_cancelled".into()))};
        Ok(match response {
            Ok(value) => CallToolResult::success(vec![ContentBlock::text(value.to_string())]),
            Err(error) => reject(&error),
        })
    }
}

async fn require_token(
    State(authorization): State<String>,
    request: Request<Body>,
    next: Next,
) -> Response {
    if request.headers().contains_key(ORIGIN)
        || request
            .headers()
            .get(AUTHORIZATION)
            .and_then(|value| value.to_str().ok())
            != Some(authorization.as_str())
    {
        return StatusCode::UNAUTHORIZED.into_response();
    }
    next.run(request).await
}

pub struct Bridge {
    gate: Gate,
    listed: watch::Receiver<bool>,
    worker: JoinHandle<()>,
    config: StreamableHttpServerConfig,
    port: u16,
    authorization: String,
}
impl Bridge {
    pub async fn start() -> Result<Self, String> {
        let listener = TcpListener::bind((std::net::Ipv4Addr::LOCALHOST, 0))
            .await
            .map_err(|_| "agy_isolation_unavailable")?;
        let port = listener
            .local_addr()
            .map_err(|_| "agy_isolation_unavailable")?
            .port();
        let authorization = format!(
            "Bearer {}{}",
            uuid::Uuid::new_v4().simple(),
            uuid::Uuid::new_v4().simple()
        );
        let gate = Gate::default();
        let (have, listed) = watch::channel(false);
        let tools = draft::tools()
            .into_iter()
            .map(|spec| {
                Ok(Tool::new(
                    spec["name"].as_str().ok_or("agy_protocol")?.to_owned(),
                    spec["description"]
                        .as_str()
                        .ok_or("agy_protocol")?
                        .to_owned(),
                    spec["inputSchema"]
                        .as_object()
                        .ok_or("agy_protocol")?
                        .clone(),
                ))
            })
            .collect::<Result<Vec<_>, &str>>()?;
        let handler = Handler {
            tools: Arc::new(tools),
            gate: gate.clone(),
            listed: have,
        };
        let mut config = StreamableHttpServerConfig::default()
            .with_stateful_mode(false)
            .with_json_response(true);
        config.allowed_hosts = vec!["127.0.0.1".into(), format!("127.0.0.1:{port}")];
        config.allowed_origins.clear();
        let service = StreamableHttpService::new(
            move || Ok(handler.clone()),
            Arc::new(LocalSessionManager::default()),
            config.clone(),
        );
        let router =
            Router::new()
                .nest_service("/mcp", service)
                .layer(middleware::from_fn_with_state(
                    authorization.clone(),
                    require_token,
                ));
        let worker = tokio::spawn(async move {
            let _ = axum::serve(listener, router).await;
        });
        Ok(Self {
            gate,
            listed,
            worker,
            config,
            port,
            authorization,
        })
    }
    pub fn registration(&self) -> Value {
        json!({"type":"http","name":SERVER,"url":format!("http://127.0.0.1:{}/mcp",self.port),"headers":[{"name":"Authorization","value":self.authorization}]})
    }
    pub async fn wait_catalog(&mut self) -> Result<(), String> {
        tokio::time::timeout(
            Duration::from_secs(20),
            self.listed.wait_for(|value| *value),
        )
        .await
        .map_err(|_| "agy_isolation_unavailable")?
        .map_err(|_| "agy_isolation_unavailable")?;
        Ok(())
    }
    pub fn begin(&self, session: &str) -> Result<(Guard, mpsc::Receiver<Dispatch>), String> {
        let mut state = self.gate.lock().map_err(|_| "agy_protocol")?;
        if state.active.is_some() {
            return Err("agy_protocol".into());
        }
        let id = uuid::Uuid::new_v4();
        let (sender, receiver) = mpsc::channel(TOOL_LIMIT);
        state.active = Some(Turn {
            id,
            session: session.into(),
            sender,
            grants: Vec::new(),
        });
        Ok((
            Guard {
                gate: self.gate.clone(),
                id,
            },
            receiver,
        ))
    }
}
impl Drop for Bridge {
    fn drop(&mut self) {
        self.config.cancellation_token.cancel();
        self.worker.abort();
    }
}

pub fn permission(params: &Value, allow: bool) -> Value {
    let kind = if allow { "allow_once" } else { "reject_once" };
    params["options"]
        .as_array()
        .into_iter()
        .flatten()
        .find(|option| {
            option["kind"] == kind && option["optionId"].as_str().is_some_and(valid_token)
        })
        .map(|option| json!({"outcome":"selected","optionId":option["optionId"]}))
        .unwrap_or_else(|| json!({"outcome":"cancelled"}))
}

#[derive(Default)]
pub struct ToolStatus {
    calls: HashMap<String, Invocation>,
    approved: HashSet<String>,
    dispatched: HashSet<String>,
    terminal: HashSet<String>,
    pending_outputs: HashMap<String, OutputDigest>,
    evidence: Vec<OutputDigest>,
}
impl ToolStatus {
    pub fn observe(&mut self, id: &str, call: Invocation, status: &Value) -> Result<(), String> {
        let automatic_read = call.name == "read_file";
        let terminal = matches!(status.as_str(), Some("completed" | "failed" | "cancelled"));
        if self.calls.len() >= TOOL_LIMIT
            || self.calls.contains_key(id)
            || !valid_token(id)
            || terminal && !automatic_read
        {
            return Err("agy_tool_blocked".into());
        }
        self.calls.insert(id.into(), call);
        if terminal {
            self.terminal.insert(id.into());
        }
        Ok(())
    }
    pub fn invocation(
        &self,
        value: &Value,
        work: &Path,
        data: &Path,
        session: &str,
    ) -> Option<Invocation> {
        invocation(value).or_else(|| spill_invocation(value, work, data, session, &self.evidence))
    }
    pub fn authorize(&mut self, id: &str, call: Invocation) -> Result<(), String> {
        if self.calls.get(id) != Some(&call) || !self.approved.insert(id.into()) {
            return Err("agy_tool_blocked".into());
        }
        Ok(())
    }
    pub fn deliver(&mut self, id: &str) -> Result<(), String> {
        if !self.approved.contains(id) || !self.dispatched.insert(id.into()) {
            return Err("agy_tool_blocked".into());
        }
        Ok(())
    }
    pub fn remember_output(&mut self, id: &str, value: &Value) {
        self.pending_outputs
            .insert(id.into(), OutputDigest::new(value.to_string().as_bytes()));
    }
    pub fn update(&mut self, id: &str, value: &Value) -> Result<(), String> {
        let call = self.calls.get(id).ok_or("agy_tool_blocked")?;
        let automatic_read = call.name == "read_file";
        let expected_name = if automatic_read {
            "read_file"
        } else {
            "call_mcp_tool"
        };
        let changed = value.get("rawInput").is_some_and(|raw| {
            if automatic_read {
                raw != &call.arguments
            } else {
                raw["ServerName"] != SERVER
                    || raw["ToolName"] != call.name
                    || raw["Arguments"] != call.arguments
            }
        });
        if value
            .get("name")
            .is_some_and(|value| value != expected_name)
            || changed
        {
            return Err("agy_tool_blocked".into());
        }
        if matches!(
            value["status"].as_str(),
            Some("completed" | "failed" | "cancelled")
        ) {
            if !automatic_read && (!self.approved.contains(id) || !self.dispatched.contains(id)) {
                return Err("agy_tool_blocked".into());
            }
            self.terminal.insert(id.into());
            if let Some(digest) = self.pending_outputs.remove(id)
                && value["status"] == "completed"
            {
                self.evidence.push(digest);
            }
        }
        Ok(())
    }
    pub fn complete(&self) -> bool {
        self.calls.iter().all(|(id, call)| {
            self.terminal.contains(id)
                && (call.name == "read_file"
                    || (self.approved.contains(id) && self.dispatched.contains(id)))
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn invocation_matches_only_known_tools_on_this_server() {
        assert!(invocation(&json!({"name":"call_mcp_tool","rawInput":{"ServerName":SERVER,"ToolName":"wave_stage_edit","Arguments":{"operation":"gain","value":-300}}})).is_some());
        assert!(invocation(&json!({"name":"call_mcp_tool","rawInput":{"ServerName":SERVER,"ToolName":"read_file","Arguments":{}}})).is_none());
    }

    #[test]
    fn spill_requires_completed_editor_output_and_exact_session_file() {
        let temporary = tempfile::tempdir().unwrap();
        let work = temporary.path().canonicalize().unwrap();
        let output =
            work.join("antigravity-cli/brain/session/.system_generated/steps/1/output.txt");
        fs::create_dir_all(output.parent().unwrap()).unwrap();
        let content = json!({"script":"A longer script."});
        fs::write(&output, content.to_string()).unwrap();
        let read = json!({"name":"read_file","kind":"read","rawInput":{"Path":output}});

        let mut status = ToolStatus::default();
        let inspect = Invocation {
            name: "wave_inspect_draft".into(),
            arguments: json!({}),
        };
        status
            .observe("inspect", inspect.clone(), &json!("in_progress"))
            .unwrap();
        status.authorize("inspect", inspect).unwrap();
        status.deliver("inspect").unwrap();
        status.remember_output("inspect", &content);
        assert!(status.invocation(&read, &work, &work, "session").is_none());
        status
            .update("inspect", &json!({"status":"completed"}))
            .unwrap();

        assert!(status.invocation(&read, &work, &work, "other").is_none());
        let original = content.to_string();
        fs::write(&output, original.replace("longer", "secret")).unwrap();
        assert!(status.invocation(&read, &work, &work, "session").is_none());
        fs::write(&output, original).unwrap();
        let call = status.invocation(&read, &work, &work, "session").unwrap();
        status.observe("spill", call, &json!("completed")).unwrap();
        assert!(status.complete());
        assert!(
            status
                .update("spill", &json!({"rawInput":{"Path":"unrelated"}}))
                .is_err()
        );
        #[cfg(unix)]
        {
            let moved = output.with_file_name("copied.txt");
            fs::rename(&output, &moved).unwrap();
            std::os::unix::fs::symlink(moved, &output).unwrap();
            assert!(status.invocation(&read, &work, &work, "session").is_none());
        }
    }

    #[tokio::test]
    async fn one_time_grant_is_scoped_to_exact_turn_and_arguments() {
        let gate = Gate::default();
        let id = uuid::Uuid::new_v4();
        let (send, mut receive) = mpsc::channel(4);
        gate.lock().unwrap().active = Some(Turn {
            id,
            session: "test".into(),
            sender: send,
            grants: Vec::new(),
        });
        let guard = Guard {
            gate: gate.clone(),
            id,
        };
        let call = Invocation {
            name: "wave_stage_edit".into(),
            arguments: json!({"operation":"gain","value":-300}),
        };
        guard.grant("approved".into(), call.clone()).unwrap();
        assert!(
            admit(
                &gate,
                Some("other"),
                Some("other"),
                Some("token"),
                call.clone()
            )
            .is_err()
        );
        let mut wrong = call.clone();
        wrong.arguments = json!({"text":"another"});
        assert!(admit(&gate, Some("test"), Some("test"), Some("token"), wrong).is_err());
        let response = admit(
            &gate,
            Some("test"),
            Some("test"),
            Some("token"),
            call.clone(),
        )
        .unwrap();
        assert!(!guard.pending());
        assert!(
            admit(
                &gate,
                Some("test"),
                Some("test"),
                Some("token"),
                call.clone()
            )
            .is_err()
        );
        let dispatch = receive.recv().await.unwrap();
        assert_eq!(dispatch.call_id, "approved");
        dispatch.response.send(Ok(json!({"staged":true}))).unwrap();
        assert_eq!(response.await.unwrap().unwrap()["staged"], true);
        guard.grant("second".into(), call.clone()).unwrap();
        drop(guard);
        assert!(admit(&gate, Some("test"), Some("test"), Some("second"), call).is_err());
    }
}
