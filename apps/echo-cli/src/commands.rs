//! Argument routing for the Wave operator CLI.

use clap::{Parser, Subcommand};

use super::{
    capabilities, catalog, credentials, edit, import, library, list, models, probe, search,
    semantic_search, transcribe, waveform,
};

#[derive(Debug, Parser)]
#[command(name = "wave-cli", about = "Wave operator commands")]
pub(crate) struct Cli {
    #[command(subcommand)]
    pub(crate) command: Command,
}

#[derive(Debug, Subcommand)]
pub(crate) enum Command {
    /// Reports actual CLI coverage; optional read-only Infer Core compatibility check.
    Capabilities {
        #[arg(long)]
        check_infer: bool,
        /// Explicit development endpoint override; never submitted as an inference job.
        #[arg(long, requires = "check_infer")]
        endpoint: Option<String>,
    },
    /// Inspect or edit independent saved-state sessions through versioned JSON.
    Edit {
        #[command(subcommand)]
        command: edit::EditCommand,
    },
    /// Creates (or opens) a catalog at the given `SQLite` path.
    Init {
        /// Catalog database path.
        catalog: std::path::PathBuf,
    },
    /// Imports one recording into the catalog (idempotent by content).
    Import {
        /// Catalog database path.
        catalog: std::path::PathBuf,
        /// Recording file to import.
        source: std::path::PathBuf,
    },
    /// Lists registered assets, newest import first.
    List {
        /// Catalog database path.
        catalog: std::path::PathBuf,
    },
    /// Probes one recording without modifying it.
    Probe {
        /// Recording file to probe.
        source: std::path::PathBuf,
        /// Emit one versioned JSON object with explicit units, without raw metadata.
        #[arg(long)]
        json: bool,
    },
    /// Builds a waveform pyramid and publishes it into the cache.
    Waveform {
        /// Cache root directory.
        cache: std::path::PathBuf,
        /// Recording file to analyze.
        source: std::path::PathBuf,
    },
    /// Reports cataloged model presence in the model root.
    Models {
        /// Model root (HF hub cache layout); defaults to the standard cache.
        #[arg(long)]
        root: Option<std::path::PathBuf>,
    },
    /// Imports an owner-only Infer Runtime consumer credential into Echo.
    ImportInferCredential {
        /// Protected source token file (must be owner-only).
        source: std::path::PathBuf,
    },
    /// Transcribes a recording through Infer Runtime and records evidence.
    Transcribe {
        /// Catalog database path.
        catalog: std::path::PathBuf,
        /// Recording file to transcribe.
        source: std::path::PathBuf,
        /// Explicit development endpoint override (default: env override, then Discovery).
        #[arg(long)]
        endpoint: Option<String>,
    },
    /// Adds a scan root and queues its scan.
    AddRoot {
        /// Catalog database path.
        catalog: std::path::PathBuf,
        /// Directory to watch.
        root: std::path::PathBuf,
    },
    /// Lists configured scan roots.
    Roots {
        /// Catalog database path.
        catalog: std::path::PathBuf,
    },
    /// Scans all enabled roots and processes the job queue to completion.
    Scan {
        /// Catalog database path.
        catalog: std::path::PathBuf,
        /// Cache root (default: `ECHO_CACHE` or `cache`).
        #[arg(long)]
        cache: Option<std::path::PathBuf>,
        /// Explicit development endpoint override (default: env override, then Discovery).
        #[arg(long)]
        endpoint: Option<String>,
        /// Worker threads (default 2).
        #[arg(long, default_value = "2")]
        workers: std::num::NonZeroUsize,
    },
    /// Reports job queue statistics and failures.
    Jobs {
        /// Catalog database path.
        catalog: std::path::PathBuf,
    },
    /// Searches indexed transcripts.
    Search {
        /// Catalog database path.
        catalog: std::path::PathBuf,
        /// Search query.
        query: String,
        /// Maximum hits (default 20).
        #[arg(long, default_value_t = 20)]
        limit: u64,
    },
    /// Searches by natural-language meaning using Echo's local semantic index.
    SemanticSearch {
        /// Catalog database path.
        catalog: std::path::PathBuf,
        /// Natural-language query. It is embedded ephemerally and not persisted.
        query: String,
        /// Explicit development endpoint override (default: env override, then Discovery).
        #[arg(long)]
        endpoint: Option<String>,
        /// Maximum hits (default 20).
        #[arg(long, default_value_t = 20)]
        limit: u64,
    },
}

pub(crate) fn run(arguments: impl Iterator<Item = String>) -> anyhow::Result<()> {
    let cli = Cli::parse_from(std::iter::once("wave-cli".to_owned()).chain(arguments));
    match cli.command {
        Command::Capabilities {
            check_infer,
            endpoint,
        } => capabilities::run(check_infer, endpoint),
        Command::Edit { command } => edit::run(command),
        Command::Init { catalog } => catalog::run_init(&catalog),
        Command::Import { catalog, source } => import::run_import(&catalog, &source),
        Command::List { catalog } => list::run_list(&catalog),
        Command::Probe { source, json } => probe::run_probe(&source, json),
        Command::Waveform { cache, source } => waveform::run_waveform(&cache, &source),
        Command::Models { root } => {
            let root = root.unwrap_or_else(models::default_model_root);
            models::run_models(&root)
        }
        Command::ImportInferCredential { source } => credentials::run_import(&source),
        Command::Transcribe {
            catalog,
            source,
            endpoint,
        } => {
            let endpoint = endpoint.unwrap_or_else(transcribe::default_runtime_endpoint);
            transcribe::run_transcribe(&catalog, &source, &endpoint)
        }
        Command::AddRoot { catalog, root } => library::run_add_root(&catalog, &root),
        Command::Roots { catalog } => library::run_list_roots(&catalog),
        Command::Scan {
            catalog,
            cache,
            endpoint,
            workers,
        } => {
            let cache = cache.unwrap_or_else(library::default_cache_root);
            let endpoint = endpoint.unwrap_or_else(transcribe::default_runtime_endpoint);
            library::run_scan(&catalog, &cache, &endpoint, workers.get())
        }
        Command::Jobs { catalog } => library::run_jobs(&catalog),
        Command::Search {
            catalog,
            query,
            limit,
        } => search::run_search(&catalog, &query, limit),
        Command::SemanticSearch {
            catalog,
            query,
            endpoint,
            limit,
        } => {
            let endpoint = endpoint.unwrap_or_else(transcribe::default_runtime_endpoint);
            semantic_search::run_search(&catalog, &query, &endpoint, limit)
        }
    }
}

#[cfg(test)]
mod tests;
