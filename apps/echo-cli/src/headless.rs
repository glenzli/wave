//! Bounded JSON-lines transport for the shared independent editor service.
use clap::{ArgGroup, Args};
use echo_desktop_bridge::headless_editor::{EditingSession, OpenRequest, SessionInput};
use serde_json::{Value, json};
use std::{
    io::{self, BufRead, Write},
    path::PathBuf,
};

#[derive(Debug, Args)]
#[command(group(ArgGroup::new("admission").required(true).args(["input", "project", "resume"])))]
pub(crate) struct RunArgs {
    /// New non-existing session directory, or the existing tool root with --resume.
    #[arg(long)]
    session: PathBuf,
    /// Import a single local audio file. Original bytes are copied and verified.
    #[arg(long)]
    input: Option<PathBuf>,
    /// Open exactly the selected saved single-source .echo project into a new root.
    #[arg(long, requires = "project_hash")]
    project: Option<PathBuf>,
    #[arg(long, requires = "project", conflicts_with_all = ["input", "resume"])]
    project_hash: Option<String>,
    /// Resume the same tool session and its durable idempotency receipts.
    #[arg(long)]
    resume: bool,
}

const MAX_REQUEST_BYTES: usize = 65_536;
enum Frame {
    Bytes(Vec<u8>),
    TooLarge,
}
fn read_frame(input: &mut impl BufRead) -> io::Result<Option<Frame>> {
    let mut bytes = Vec::new();
    let mut too_large = false;
    let mut received = false;
    loop {
        let chunk = input.fill_buf()?;
        if chunk.is_empty() {
            return Ok(received.then_some(if too_large {
                Frame::TooLarge
            } else {
                Frame::Bytes(bytes)
            }));
        }
        received = true;
        let newline = chunk.iter().position(|byte| *byte == b'\n');
        let count = newline.unwrap_or(chunk.len());
        if !too_large {
            if count > MAX_REQUEST_BYTES - bytes.len() {
                too_large = true;
                bytes.clear();
            } else {
                bytes.extend_from_slice(&chunk[..count]);
            }
        }
        input.consume(count + usize::from(newline.is_some()));
        if newline.is_some() {
            return Ok(Some(if too_large {
                Frame::TooLarge
            } else {
                Frame::Bytes(bytes)
            }));
        }
    }
}
fn write_response(output: &mut impl Write, value: &Value) -> io::Result<()> {
    writeln!(output, "{value}")?;
    output.flush()
}
fn error(code: &str, message: &str) -> Value {
    json!({"schema_version":1,"ok":false,"error":{"code":code,"message":message}})
}
fn serve(
    session: &EditingSession,
    input: &mut impl BufRead,
    output: &mut impl Write,
) -> anyhow::Result<()> {
    let snapshot: Value = serde_json::from_str(&session.request(r#"{"command":"snapshot"}"#))?;
    if snapshot["ok"] != true {
        write_response(output, &snapshot)?;
        anyhow::bail!("cannot verify editing session snapshot");
    }
    write_response(
        output,
        &json!({"schema_version":1,"ok":true,"command":"ready","host":"wave-cli","snapshot":snapshot}),
    )?;
    while let Some(frame) = read_frame(input)? {
        let response = match frame {
            Frame::TooLarge => error("request_too_large", "maximum request size is 65536 bytes"),
            Frame::Bytes(bytes) => match std::str::from_utf8(&bytes) {
                Ok(request) => serde_json::from_str(&session.request(request))?,
                Err(_) => error("invalid_utf8", "JSON must be UTF-8"),
            },
        };
        write_response(output, &response)?;
        if response["ok"] == true && response["command"] == "quit" {
            break;
        }
    }
    Ok(())
}
pub(crate) fn run(arguments: RunArgs) -> anyhow::Result<()> {
    // Resolve command-line relative paths once. The service never changes cwd.
    let input = if let Some(source) = arguments.input {
        SessionInput::Audio {
            source: std::path::absolute(source)?,
        }
    } else if let Some(path) = arguments.project {
        SessionInput::Project {
            path: std::path::absolute(path)?,
            content_hash_blake3: arguments
                .project_hash
                .ok_or_else(|| anyhow::anyhow!("--project-hash required"))?,
        }
    } else {
        SessionInput::Resume
    };
    let request = OpenRequest {
        session_root: std::path::absolute(arguments.session)?,
        input,
    };
    let mut output = io::BufWriter::new(io::stdout().lock());
    let session = match EditingSession::open(request) {
        Ok(session) => session,
        Err(error) => {
            write_response(&mut output, &error.to_json())?;
            return Err(error.into());
        }
    };
    serve(&session, &mut io::stdin().lock(), &mut output)
}

#[cfg(test)]
mod tests;
