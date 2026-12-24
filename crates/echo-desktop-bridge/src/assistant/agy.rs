//! Gemini via the installed Antigravity ACP client. ACP setup follows the
//! isolated session pattern in Storybook Co-Editor (MIT), with a private
//! authenticated MCP bridge and per-operation ACP permission grants.
use super::{
    agy_tools::{self, Bridge, ToolStatus},
    draft, runtime, session,
};
use serde_json::{Value, json};
use std::{path::Path, process::Stdio, time::Duration};
use tokio::{
    io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader},
    process::{Child, ChildStdin, ChildStdout, Command},
};

const MAX_FRAME: u64 = 4 * 1024 * 1024;
const MAX_REPLY: usize = 512 * 1024;

pub async fn catalog(binary: &Path) -> Result<Vec<Value>, String> {
    let work = tempfile::tempdir().map_err(|_| "agy_unavailable")?;
    let bytes = runtime::read_command(binary, &["models"], work.path(), Duration::from_secs(40))
        .await
        .map_err(|_| "agy_request_failed")?;
    parse_catalog(std::str::from_utf8(&bytes).map_err(|_| "agy_protocol")?)
}

fn parse_catalog(output: &str) -> Result<Vec<Value>, String> {
    let mut rows = Vec::new();
    for line in output.lines() {
        let Some((id, name)) = line.split_once('\t') else {
            continue;
        };
        if id.is_empty()
            || id.len() > 128
            || id.chars().any(|c| c.is_whitespace() || c.is_control())
            || name.trim().is_empty()
            || name.chars().any(char::is_control)
        {
            return Err("agy_protocol".into());
        }
        if rows.iter().any(|row: &Value| row["model"] == id) {
            continue;
        }
        let effort = agy_effort(id);
        rows.push(json!({"model":id,"displayName":name,"isDefault":false,"hidden":false,
            "defaultReasoningEffort":effort,"supportedReasoningEfforts":if effort.is_empty(){Vec::new()}else{vec![json!({"reasoningEffort":effort})]}}));
    }
    if rows.is_empty() {
        return Err("agy_model_unavailable".into());
    }
    Ok(rows)
}

fn agy_effort(id: &str) -> &str {
    let suffix = id.rsplit('-').next().unwrap_or("");
    if matches!(
        suffix,
        "none" | "minimal" | "low" | "medium" | "high" | "xhigh" | "max" | "ultra"
    ) {
        suffix
    } else {
        ""
    }
}

#[cfg(target_os = "macos")]
fn profile_path(kind: &str, path: &Path) -> Result<String, String> {
    let path = path
        .to_str()
        .filter(|path| !path.chars().any(char::is_control))
        .ok_or("agy_isolation_unavailable")?;
    Ok(format!(
        "({kind} {})",
        serde_json::to_string(path).map_err(|_| "agy_isolation_unavailable")?
    ))
}

#[cfg(target_os = "macos")]
fn isolated_command(
    binary: &Path,
    home: &Path,
    data: &Path,
    work: &Path,
    project: &Path,
) -> Result<Command, String> {
    let home_scope = profile_path("subpath", home)?;
    let data_scope = profile_path("subpath", data)?;
    let work_scope = profile_path("subpath", work)?;
    let auth = profile_path("literal", &home.join(".gemini/antigravity-unified-session"))?;
    let keychains = profile_path("subpath", &home.join("Library/Keychains"))?;
    let executable = profile_path("literal", binary)?;
    let project_scope = profile_path("subpath", project)?;
    // The client uses its own signed-in account. Block personal instructions and
    // all project reads/writes at the OS boundary even if an agent tries a tool.
    let profile = format!(
        "(version 1)(allow default)\n\
        (deny file-read-data (require-all {home_scope} (require-not (require-any {data_scope} {work_scope} {auth} {keychains} {executable}))))\n\
        (deny file-write* (require-all {home_scope} (require-not (require-any {data_scope} {work_scope} {auth}))))\n\
        (deny file-read-data file-write* {project_scope})"
    );
    let mut command = Command::new("/usr/bin/sandbox-exec");
    command.arg("-p").arg(profile).arg(binary);
    Ok(command)
}

#[cfg(not(target_os = "macos"))]
fn isolated_command(
    _binary: &Path,
    _home: &Path,
    _data: &Path,
    _work: &Path,
    _project: &Path,
) -> Result<Command, String> {
    Err("agy_isolation_unavailable".into())
}

pub struct Connection {
    child: Child,
    stdin: ChildStdin,
    stdout: BufReader<ChildStdout>,
    read_buffer: Vec<u8>,
    bridge: Bridge,
    _data: tempfile::TempDir,
    _work: tempfile::TempDir,
    id: String,
    next_id: u64,
}

impl Connection {
    pub async fn open(
        binary: &Path,
        project: &Path,
        model: &str,
        effort: &str,
    ) -> Result<Self, String> {
        if agy_effort(model) != effort {
            return Err("agy_model_unavailable".into());
        }
        let home = std::env::home_dir()
            .and_then(|h| h.canonicalize().ok())
            .ok_or("agy_isolation_unavailable")?;
        let data = tempfile::Builder::new()
            .prefix(".wave-agy-session-")
            .tempdir_in(&home)
            .map_err(|_| "agy_isolation_unavailable")?;
        let data_path = data
            .path()
            .canonicalize()
            .map_err(|_| "agy_isolation_unavailable")?;
        let data_name = data_path
            .file_name()
            .and_then(|n| n.to_str())
            .ok_or("agy_isolation_unavailable")?;
        let work = tempfile::Builder::new()
            .prefix("wave-agy-work-")
            .tempdir()
            .map_err(|_| "agy_isolation_unavailable")?;
        let work_path = work
            .path()
            .canonicalize()
            .map_err(|_| "agy_isolation_unavailable")?;
        let project_path = project.canonicalize().map_err(|_| "project_missing")?;
        let bridge = Bridge::start().await?;
        let mut command = isolated_command(binary, &home, &data_path, &work_path, &project_path)?;
        let mut child = command
            .arg("acp")
            .arg("--sandbox")
            .arg("--include-default-customizations=false")
            .arg("--disable-telemetry=true")
            .arg(format!("--gemini-dir={data_name}"))
            .arg("--app-data-dir=antigravity-cli")
            .current_dir(&work_path)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .env_remove("WAVE_INFER_CREDENTIAL_FILE")
            .env_remove("VOX_INFER_CREDENTIAL_FILE")
            .env_remove("INFER_API_KEY")
            .kill_on_drop(true)
            .spawn()
            .map_err(|_| "agy_unavailable")?;
        let stdin = child.stdin.take().ok_or("agy_disconnected")?;
        let stdout = BufReader::new(child.stdout.take().ok_or("agy_disconnected")?);
        let mut connection = Self {
            child,
            stdin,
            stdout,
            read_buffer: Vec::new(),
            bridge,
            _data: data,
            _work: work,
            id: String::new(),
            next_id: 1,
        };
        let hello = connection.call("initialize",json!({"protocolVersion":1,"clientCapabilities":{"fs":{"readTextFile":false,"writeTextFile":false},"terminal":false},"clientInfo":{"name":"wave-editor","version":env!("CARGO_PKG_VERSION")}})).await?;
        if hello["protocolVersion"] != 1
            || hello.pointer("/agentCapabilities/mcpCapabilities/http") != Some(&json!(true))
            || hello.pointer("/agentCapabilities/_meta/antigravity/systemPrompt/append")
                != Some(&json!(true))
        {
            return Err("agy_isolation_unavailable".into());
        }
        let instructions = format!(
            "{}\n\nAGY: Use call_mcp_tool with ServerName=wave_editor, ToolName and Arguments. The registered tool schemas are below. For edit requests inspect current context first then stage precise operations. For discussion no operations are needed. Repair failed tool arguments. When ACP spills a previous completed tool result into its output.txt artifact, only read that exact verified response in this session. Call no other files, tools, shell or web.\n{}",
            session::CREATIVE_INSTRUCTIONS,
            json!(draft::tools())
        );
        let started = connection.call("session/new",json!({"cwd":work_path,"mcpServers":[connection.bridge.registration()],"_meta":{"antigravity":{"systemPrompt":{"append":instructions}}}})).await?;
        connection.id = started["sessionId"]
            .as_str()
            .filter(|id| !id.is_empty() && id.len() <= 128 && !id.chars().any(char::is_control))
            .ok_or("agy_protocol")?
            .into();
        if started
            .pointer("/modes/currentModeId")
            .and_then(Value::as_str)
            != Some("default")
        {
            return Err("agy_isolation_unavailable".into());
        }
        if !started
            .pointer("/models/availableModels")
            .and_then(Value::as_array)
            .is_some_and(|models| models.iter().any(|entry| entry["modelId"] == model))
        {
            return Err("agy_model_not_in_session".into());
        }
        connection.bridge.wait_catalog().await?;
        if started
            .pointer("/models/currentModelId")
            .and_then(Value::as_str)
            != Some(model)
        {
            connection
                .call(
                    "session/set_model",
                    json!({"sessionId":connection.id,"modelId":model}),
                )
                .await?;
        }
        Ok(connection)
    }

    async fn send(&mut self, value: Value) -> Result<(), String> {
        let mut bytes = serde_json::to_vec(&value).map_err(|_| "agy_protocol")?;
        if bytes.len() as u64 > MAX_FRAME {
            return Err("agy_protocol".into());
        }
        bytes.push(b'\n');
        self.stdin
            .write_all(&bytes)
            .await
            .map_err(|_| "agy_disconnected")?;
        self.stdin
            .flush()
            .await
            .map_err(|_| "agy_disconnected".into())
    }

    async fn next(&mut self) -> Result<Value, String> {
        loop {
            let remaining = MAX_FRAME + 1 - self.read_buffer.len() as u64;
            let size = (&mut self.stdout)
                .take(remaining)
                .read_until(b'\n', &mut self.read_buffer)
                .await
                .map_err(|_| "agy_disconnected")?;
            if size == 0 {
                return Err("agy_disconnected".into());
            }
            if self.read_buffer.len() as u64 > MAX_FRAME {
                return Err("agy_protocol".into());
            }
            if self.read_buffer.last() != Some(&b'\n') {
                continue;
            }
            let bytes = std::mem::take(&mut self.read_buffer);
            if bytes.iter().all(u8::is_ascii_whitespace) {
                continue;
            }
            return serde_json::from_slice(&bytes).map_err(|_| "agy_protocol".into());
        }
    }

    async fn request(&mut self, method: &str, params: Value) -> Result<u64, String> {
        let id = self.next_id;
        self.next_id += 1;
        self.send(json!({"jsonrpc":"2.0","id":id,"method":method,"params":params}))
            .await?;
        Ok(id)
    }

    async fn reject(&mut self, message: &Value) -> Result<(), String> {
        let reply = if message["method"] == "session/request_permission" {
            json!({"jsonrpc":"2.0","id":message["id"],"result":{"outcome":agy_tools::permission(&message["params"],false)}})
        } else {
            json!({"jsonrpc":"2.0","id":message["id"],"error":{"code":-32000,"message":"Wave authorizes only its private editor tools."}})
        };
        self.send(reply).await?;
        Err("agy_tool_blocked".into())
    }

    async fn call(&mut self, method: &str, params: Value) -> Result<Value, String> {
        let id = self.request(method, params).await?;
        loop {
            let message = self.next().await?;
            if message.get("id").is_some() && message["method"].is_string() {
                self.reject(&message).await?;
            }
            if message["id"].as_u64() != Some(id) {
                continue;
            }
            if message.get("error").is_some() {
                return Err("agy_request_failed".into());
            }
            return message
                .get("result")
                .cloned()
                .ok_or_else(|| "agy_protocol".into());
        }
    }

    pub async fn turn(
        &mut self,
        model: &str,
        input: String,
        draft: &mut draft::Draft,
        mut progress: impl FnMut(Value),
    ) -> Result<session::TurnReply, String> {
        let (guard, mut requests) = self.bridge.begin(&self.id)?;
        let id = self
            .request(
                "session/prompt",
                json!({"sessionId":self.id,"prompt":[{"type":"text","text":input}]}),
            )
            .await?;
        let mut calls = ToolStatus::default();
        let mut output = String::new();
        let mut message_id = None;
        let mut completed = 0usize;
        loop {
            let message = tokio::select! {
                biased;
                Some(dispatch)=requests.recv()=>{
                    calls.deliver(&dispatch.call_id)?;
                    if dispatch.response.is_closed(){return Err("conversation_cancelled".into());}
                    let name=dispatch.invocation.name;
                    progress(json!({"phase":"tool","tool":name,"status":"running"}));
                    let result=draft.execute(&name,dispatch.invocation.arguments).and_then(|value|{
                        if value.to_string().len()>agy_tools::REPLY_LIMIT{Err("codex_context_too_large".into())}else{Ok(value)}
                    });
                    let success=result.is_ok();
                    if let Ok(value)=&result {calls.remember_output(&dispatch.call_id,value);}
                    dispatch.response.send(result).map_err(|_|"conversation_cancelled")?;
                    if success{completed+=1;}
                    progress(json!({"phase":"tool","tool":name,"status":if success{"completed"}else{"failed"}}));
                    continue;
                }
                message=self.next()=>message?,
            };
            if message.get("id").is_some() && message["method"].is_string() {
                let params = &message["params"];
                let tool = &params["toolCall"];
                if message["method"] != "session/request_permission"
                    || params["sessionId"] != self.id
                {
                    self.reject(&message).await?;
                    continue;
                }
                let call_id = tool["toolCallId"]
                    .as_str()
                    .filter(|id| agy_tools::valid_token(id))
                    .ok_or("agy_tool_blocked")?;
                let call = calls
                    .invocation(tool, self._work.path(), self._data.path(), &self.id)
                    .ok_or("agy_tool_blocked")?;
                let permission = agy_tools::permission(params, true);
                if permission["outcome"] != "selected" {
                    self.reject(&message).await?;
                }
                calls.authorize(call_id, call.clone())?;
                if call.name != "read_file" {
                    guard.grant(call_id.to_owned(), call)?;
                }
                self.send(
                    json!({"jsonrpc":"2.0","id":message["id"],"result":{"outcome":permission}}),
                )
                .await?;
                continue;
            }
            if message["id"].as_u64() == Some(id) {
                if message
                    .pointer("/result/stopReason")
                    .and_then(Value::as_str)
                    != Some("end_turn")
                    || guard.pending()
                    || !calls.complete()
                {
                    return Err("agy_request_failed".into());
                }
                if let Some(error) = provider_error(&output) {
                    return Err(error.into());
                }
                if output.trim().is_empty() && completed == 0 {
                    return Err("agy_empty_reply".into());
                }
                return Ok(session::TurnReply {
                    reply: output,
                    turn_id: format!("{}:{id}", self.id),
                });
            }
            if message["method"] != "session/update" {
                continue;
            }
            let params = &message["params"];
            if params["sessionId"] != self.id {
                return Err("agy_protocol".into());
            }
            let update = &params["update"];
            match update["sessionUpdate"].as_str() {
                Some("tool_call") => {
                    let call_id = update["toolCallId"].as_str().ok_or("agy_tool_blocked")?;
                    let call = calls
                        .invocation(update, self._work.path(), self._data.path(), &self.id)
                        .ok_or("agy_tool_blocked")?;
                    calls.observe(call_id, call, &update["status"])?;
                    output.clear();
                    message_id = None;
                }
                Some("tool_call_update") => calls.update(
                    update["toolCallId"].as_str().ok_or("agy_tool_blocked")?,
                    update,
                )?,
                Some("agent_message_chunk") => {
                    let content = &update["content"];
                    let text = content["text"]
                        .as_str()
                        .filter(|_| content["type"] == "text")
                        .ok_or("agy_protocol")?;
                    if let Some(next) = update["messageId"].as_str()
                        && message_id.as_deref() != Some(next)
                    {
                        if !agy_tools::valid_token(next) {
                            return Err("agy_protocol".into());
                        }
                        output.clear();
                        message_id = Some(next.to_owned());
                    }
                    if output.len() + text.len() > MAX_REPLY {
                        return Err("agy_protocol".into());
                    }
                    output.push_str(text);
                }
                Some("current_model_update" | "model_update")
                    if update["modelId"].as_str().is_some_and(|id| id != model) =>
                {
                    return Err("agy_model_changed".into());
                }
                _ => (),
            }
        }
    }
}

impl Drop for Connection {
    fn drop(&mut self) {
        let _ = self.child.start_kill();
    }
}

// ACP 1.6.3 can return end_turn with a provider failure in a warning message.
// Treat it as a failed native turn; do not expose it as successful creative text.
fn provider_error(output: &str) -> Option<&'static str> {
    let warning = output.trim().strip_prefix('⚠')?.trim_start();
    if warning.starts_with("FAILED_PRECONDITION (code 400): User location is not supported") {
        return Some("agy_location_unavailable");
    }
    if warning.starts_with("RESOURCE_EXHAUSTED (code ") {
        return Some("agy_quota_exhausted");
    }
    if warning.starts_with("FAILED_PRECONDITION (code ")
        || warning.starts_with("UNAVAILABLE (code ")
        || warning.starts_with("INTERNAL (code ")
        || warning.starts_with("PERMISSION_DENIED (code ")
    {
        return Some("agy_request_failed");
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn real_catalog_rows_keep_exact_variants() {
        let rows=parse_catalog("Fetching available models...\ngemini-4-neon-xhigh\tGemini Neon (XHigh)\ngemini-pro-orchestrator\tOrchestrator (Carbon)\n").unwrap();
        assert_eq!(rows[0]["model"], "gemini-4-neon-xhigh");
        assert_eq!(rows[0]["defaultReasoningEffort"], "xhigh");
        assert_eq!(rows[1]["supportedReasoningEfforts"], json!([]));
    }
    #[test]
    fn explicit_provider_failure_is_not_a_completed_reply() {
        assert_eq!(
            provider_error(
                "\n⚠ FAILED_PRECONDITION (code 400): User location is not supported for the API use.\n"
            ),
            Some("agy_location_unavailable")
        );
        assert_eq!(
            provider_error("A draft mentioning FAILED_PRECONDITION."),
            None
        );
    }
}
