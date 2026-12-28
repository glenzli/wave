//! Conversation is stored in the private editor Catalog and follows a portable
//! project save/reopen. No media or credential paths enter the history.
use super::{draft::Proposal, runtime::Provider};
use crate::timeline_plan::DialogueRange;
use rusqlite::{Connection, OpenFlags, OptionalExtension};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::{path::Path, time::Duration};

const KEY: &str = "wave.assistant.conversation.v1";
const MAX_BYTES: usize = 3 * 1024 * 1024;
const MAX_EXCHANGES: usize = 80;

#[derive(Debug, Serialize, Deserialize)]
pub struct Exchange {
    pub id: String,
    #[serde(default)]
    pub conversation_id: String,
    pub user: String,
    pub provider: Provider,
    pub model: String,
    pub effort: String,
    pub status: String,
    pub reply: String,
    pub error: String,
    pub proposal: Option<Proposal>,
    pub resolution: String,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub applied_clip_ids: Vec<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub applied_dialogue_ranges: Vec<DialogueRange>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub applied_rough_cut_ranges: Vec<super::draft::Range>,
    pub turn_id: String,
}
#[derive(Debug, Serialize, Deserialize)]
pub struct Conversation {
    pub schema: String,
    pub conversation_id: String,
    pub exchanges: Vec<Exchange>,
}

fn connection(path: &Path) -> Result<Connection, String> {
    let db = Connection::open_with_flags(path, OpenFlags::SQLITE_OPEN_READ_WRITE)
        .map_err(|_| "conversation_storage")?;
    db.busy_timeout(Duration::from_secs(5))
        .map_err(|_| "conversation_storage")?;
    crate::editor_session::verify_private(&db).map_err(|_| "conversation_storage")?;
    Ok(db)
}
pub fn verify(path: &Path) -> Result<(), String> {
    connection(path).map(|_| ())
}

pub fn read(path: &Path) -> Result<Conversation, String> {
    let db = connection(path)?;
    let raw: Option<String> = db
        .query_row(
            "SELECT value FROM catalog_meta WHERE key=?1",
            [KEY],
            |row| row.get(0),
        )
        .optional()
        .map_err(|_| "conversation_storage")?;
    let history = if let Some(raw) = raw {
        if raw.len() > MAX_BYTES {
            return Err("conversation_storage".into());
        }
        let decoded: Conversation =
            serde_json::from_str(&raw).map_err(|_| "conversation_storage")?;
        if decoded.schema != KEY || decoded.exchanges.len() > MAX_EXCHANGES {
            return Err("conversation_storage".into());
        }
        decoded
    } else {
        Conversation {
            schema: KEY.into(),
            conversation_id: uuid::Uuid::now_v7().to_string(),
            exchanges: Vec::new(),
        }
    };
    Ok(history)
}
pub fn write(path: &Path, history: &Conversation) -> Result<(), String> {
    let db = connection(path)?;
    // Retain a bounded recent history; the project still contains the adopted
    // edit revisions independently of the chat record.
    let mut encoded = serde_json::to_value(history).map_err(|_| "conversation_storage")?;
    let mut data = serde_json::to_string(&encoded).map_err(|_| "conversation_storage")?;
    while data.len() > MAX_BYTES
        || encoded["exchanges"]
            .as_array()
            .is_some_and(|v| v.len() > MAX_EXCHANGES)
    {
        let rows = encoded["exchanges"]
            .as_array_mut()
            .ok_or("conversation_storage")?;
        if rows.len() <= 1 {
            return Err("conversation_storage".into());
        }
        rows.remove(0);
        data = serde_json::to_string(&encoded).map_err(|_| "conversation_storage")?;
    }
    db.execute(
        "INSERT OR REPLACE INTO catalog_meta(key,value) VALUES(?1,?2)",
        rusqlite::params![KEY, data],
    )
    .map_err(|_| "conversation_storage")?;
    Ok(())
}
pub fn recent_context(history: &Conversation) -> Value {
    let mut result = Vec::new();
    for row in history
        .exchanges
        .iter()
        .rev()
        .filter(|e| e.status == "completed" && e.conversation_id == history.conversation_id)
        .take(10)
    {
        result.push(json!({
            "user":row.user.chars().take(4000).collect::<String>(),
            "reply":row.reply.chars().take(6000).collect::<String>(),
            "proposalResolution":row.resolution,
            "appliedClipIds":row.applied_clip_ids,
            "appliedDialogueRanges":row.applied_dialogue_ranges,
            "appliedRoughCutRanges":row.applied_rough_cut_ranges
        }));
    }
    result.reverse();
    json!(result)
}
