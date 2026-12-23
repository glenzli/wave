//! Single-source compare-and-append publication through the existing Catalog owner.
//! The version precondition and append share one transaction; no GUI draft is read.

use super::{LibrarySession, SessionError, adjustment_graph_from_wire, now_millis};
use echo_catalog::{AssetLookup, find_by_id, latest_adjustment_graph, record_adjustment_graph};
use echo_domain::{AdjustmentGraph, AssetId};
use std::str::FromStr;

impl LibrarySession {
    pub fn set_asset_adjustment(
        &self,
        asset_id: &str,
        adjustment: &crate::ffi::AssetAdjustmentWire,
    ) -> Result<(), SessionError> {
        let (asset_id, graph) = self.authored_adjustment(asset_id, adjustment)?;
        self.publish_adjustment(asset_id, graph, None).map(|_| ())
    }

    pub(crate) fn set_asset_adjustment_if_current(
        &self,
        asset_id: &str,
        expected_revision: i64,
        adjustment: &crate::ffi::AssetAdjustmentWire,
    ) -> Result<i64, SessionError> {
        if expected_revision < 0 {
            return Err(SessionError {
                message: "expected adjustment revision must be nonnegative".into(),
            });
        }
        let (asset_id, graph) = self.authored_adjustment(asset_id, adjustment)?;
        self.publish_adjustment(asset_id, graph, Some(expected_revision))
    }

    fn authored_adjustment(
        &self,
        asset_id: &str,
        adjustment: &crate::ffi::AssetAdjustmentWire,
    ) -> Result<(AssetId, AdjustmentGraph), SessionError> {
        let asset_id = AssetId::from_str(asset_id).map_err(|error| SessionError {
            message: format!("invalid asset id {asset_id}: {error}"),
        })?;
        let duration = self.catalog.with_transaction(|transaction| {
            match find_by_id(transaction, asset_id)? {
                AssetLookup::Found(asset) => {
                    asset.original.duration_millis.ok_or_else(|| SessionError {
                        message: "asset duration is not available".to_owned(),
                    })
                }
                AssetLookup::NotFound => Err(SessionError {
                    message: format!("asset {asset_id} not found"),
                }),
            }
        })?;
        Ok((asset_id, adjustment_graph_from_wire(duration, adjustment)?))
    }

    fn publish_adjustment(
        &self,
        asset_id: AssetId,
        graph: AdjustmentGraph,
        expected_revision: Option<i64>,
    ) -> Result<i64, SessionError> {
        self.catalog.with_transaction(|transaction| {
            if let Some(expected) = expected_revision {
                let current = latest_adjustment_graph(transaction, asset_id)?.map_or(0, |revision| revision.revision_id);
                if current != expected {
                    return Err(SessionError { message: format!(
                        "[adjustment_revision_conflict] source changed since this draft was opened (expected {expected}, current {current})"
                    ) });
                }
            }
            Ok(record_adjustment_graph(transaction, asset_id, graph, now_millis())?.revision_id)
        })
    }
}

#[cfg(test)]
mod tests;
