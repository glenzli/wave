//! Local provider discovery. Configuration is an explicit desktop preference;
//! a model tool cannot choose a CLI or change accounts.
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::{
    path::{Path, PathBuf},
    process::Stdio,
    time::Duration,
};
use tokio::{io::AsyncReadExt, process::Command};

#[derive(Clone, Copy, Debug, Default, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "lowercase")]
pub enum Provider {
    #[default]
    Codex,
    Agy,
}

impl Provider {
    pub fn unavailable(self) -> &'static str {
        match self {
            Self::Codex => "codex_unavailable",
            Self::Agy => "agy_unavailable",
        }
    }
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Catalog {
    pub executable: String,
    pub version: String,
    pub models: Vec<Value>,
}

fn executable(path: &Path) -> Option<PathBuf> {
    if !path.is_absolute() {
        return None;
    }
    let path = path.canonicalize().ok()?;
    let meta = path.metadata().ok()?;
    if !meta.is_file() {
        return None;
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        if meta.permissions().mode() & 0o111 == 0 {
            return None;
        }
    }
    Some(path)
}

fn locations(provider: Provider) -> Vec<PathBuf> {
    let mut paths = Vec::new();
    if provider == Provider::Codex {
        paths.extend([
            PathBuf::from("/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex"),
            PathBuf::from("/Applications/Codex.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"),
            PathBuf::from("/Applications/Codex.app/Contents/Resources/codex-cli/bin/codex"),
        ]);
    }
    let name = match provider {
        Provider::Codex => "codex",
        Provider::Agy => "agy",
    };
    if let Some(home) = std::env::home_dir() {
        paths.push(home.join(".local/bin").join(name));
    }
    paths.extend(
        ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]
            .into_iter()
            .map(|path| Path::new(path).join(name)),
    );
    if let Some(path) = std::env::var_os("PATH") {
        paths.extend(
            std::env::split_paths(&path)
                .take(64)
                .filter(|dir| dir.is_absolute())
                .map(|dir| dir.join(name)),
        );
    }
    paths
}

pub struct Runtime {
    pub path: PathBuf,
    pub version: String,
}

pub async fn resolve(provider: Provider, configured: Option<&str>) -> Result<Runtime, String> {
    let env_key = match provider {
        Provider::Codex => "WAVE_CODEX_BINARY",
        Provider::Agy => "WAVE_AGY_BINARY",
    };
    let explicit = configured
        .filter(|s| !s.is_empty())
        .map(PathBuf::from)
        .or_else(|| {
            std::env::var_os(env_key)
                .filter(|s| !s.is_empty())
                .map(PathBuf::from)
        });
    // An operator-configured path is authoritative, including when unavailable.
    let paths = explicit
        .map(|p| vec![p])
        .unwrap_or_else(|| locations(provider));
    for path in paths.iter().filter_map(|p| executable(p)) {
        #[cfg(target_os = "macos")]
        if provider == Provider::Agy {
            let mut check = Command::new("/usr/bin/codesign");
            check.args(["--verify", "--strict", "-R=anchor apple generic and certificate leaf[subject.OU] = \"EQHXZ8M8AV\" and identifier \"cli\""])
                .arg(&path).stdout(Stdio::null()).stderr(Stdio::null()).kill_on_drop(true);
            if !tokio::time::timeout(Duration::from_secs(5), check.status())
                .await
                .is_ok_and(|r| r.is_ok_and(|s| s.success()))
            {
                continue;
            }
        }
        let directory = tempfile::tempdir().map_err(|_| provider.unavailable())?;
        let Ok(output) = read_command(
            &path,
            &["--version"],
            directory.path(),
            Duration::from_secs(5),
        )
        .await
        else {
            continue;
        };
        let Ok(output) = String::from_utf8(output) else {
            continue;
        };
        let label = output.trim();
        let version = match provider {
            Provider::Codex => label.strip_prefix("codex-cli "),
            Provider::Agy => Some(label.strip_prefix("agy ").unwrap_or(label)),
        };
        if let Some(version) = version.filter(|v| plausible_version(v)) {
            return Ok(Runtime {
                path,
                version: version.into(),
            });
        }
    }
    Err(provider.unavailable().into())
}

fn plausible_version(value: &str) -> bool {
    let mut components = value.split(['-', '+']).next().unwrap_or("").split('.');
    let valid = (0..3).all(|_| {
        components
            .next()
            .is_some_and(|v| !v.is_empty() && v.bytes().all(|b| b.is_ascii_digit()))
    });
    valid && value.len() <= 100 && !value.chars().any(char::is_whitespace)
}

pub async fn read_command(
    binary: &Path,
    args: &[&str],
    directory: &Path,
    timeout: Duration,
) -> Result<Vec<u8>, String> {
    let mut child = Command::new(binary)
        .args(args)
        .current_dir(directory)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .env_remove("WAVE_INFER_CREDENTIAL_FILE")
        .env_remove("VOX_INFER_CREDENTIAL_FILE")
        .env_remove("INFER_API_KEY")
        .kill_on_drop(true)
        .spawn()
        .map_err(|_| "provider_unavailable")?;
    let stdout = child.stdout.take().ok_or("provider_unavailable")?;
    tokio::time::timeout(timeout, async {
        let mut bytes = Vec::new();
        stdout
            .take(1024 * 1024 + 1)
            .read_to_end(&mut bytes)
            .await
            .map_err(|_| "provider_request_failed")?;
        if bytes.len() > 1024 * 1024 || !child.wait().await.is_ok_and(|s| s.success()) {
            return Err("provider_request_failed");
        }
        Ok(bytes)
    })
    .await
    .map_err(|_| "provider_timeout")?
    .map_err(str::to_owned)
}
