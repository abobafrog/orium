//! Versioned shallow group deltas; decoder reconstructs/validates before UI use.
use crate::Snapshot;
use anyhow::{Result, ensure};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};
#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Frame {
    version: u8,
    sequence: u64,
    base: Option<u64>,
    snapshot: Option<Value>,
    patch: Option<Map<String, Value>>,
}
#[derive(Default)]
pub struct Encoder {
    previous: Option<(u64, Value)>,
}
impl Encoder {
    pub fn encode(&mut self, sequence: u64, snapshot: &Snapshot) -> Result<Vec<u8>> {
        snapshot.validate()?;
        let value = serde_json::to_value(snapshot)?;
        let frame = if let Some((base, old)) = &self.previous {
            ensure!(sequence > *base, "metric sequence did not advance");
            let patch = value
                .as_object()
                .unwrap()
                .iter()
                .filter(|(k, v)| old.get(*k) != Some(*v))
                .map(|(k, v)| (k.clone(), v.clone()))
                .collect();
            Frame {
                version: 2,
                sequence,
                base: Some(*base),
                snapshot: None,
                patch: Some(patch),
            }
        } else {
            Frame {
                version: 2,
                sequence,
                base: None,
                snapshot: Some(value.clone()),
                patch: None,
            }
        };
        let bytes = serde_json::to_vec(&frame)?;
        ensure!(bytes.len() <= 32 * 1024, "metric delta frame too large");
        self.previous = Some((sequence, value));
        Ok(bytes)
    }
}
#[derive(Default)]
pub struct Decoder {
    previous: Option<(u64, Value)>,
}
impl Decoder {
    pub fn decode(&mut self, bytes: &[u8]) -> Result<Snapshot> {
        ensure!(bytes.len() <= 32 * 1024, "metric frame too large");
        let value: Value = serde_json::from_slice(bytes)?;
        if value.get("version").and_then(Value::as_u64) == Some(1) {
            let snapshot: Snapshot = serde_json::from_value(value)?;
            snapshot.validate()?;
            self.previous = None;
            return Ok(snapshot);
        }
        let frame: Frame = serde_json::from_value(value)?;
        ensure!(frame.version == 2, "unsupported metric wire version");
        let value = match (frame.base, frame.snapshot, frame.patch) {
            (None, Some(value), None) => value,
            (Some(base), None, Some(patch)) => {
                let (old_sequence, old) = self
                    .previous
                    .as_ref()
                    .ok_or_else(|| anyhow::anyhow!("delta has no base"))?;
                ensure!(
                    *old_sequence == base && frame.sequence > base,
                    "metric delta out of order"
                );
                let mut value = old.clone();
                let object = value
                    .as_object_mut()
                    .ok_or_else(|| anyhow::anyhow!("invalid snapshot object"))?;
                for (key, next) in patch {
                    ensure!(object.contains_key(&key), "unknown metric delta group");
                    object.insert(key, next);
                }
                value
            }
            _ => anyhow::bail!("invalid metric frame shape"),
        };
        let snapshot: Snapshot = serde_json::from_value(value.clone())?;
        snapshot.validate()?;
        self.previous = Some((frame.sequence, value));
        Ok(snapshot)
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    fn snapshot() -> Snapshot {
        serde_json::from_value(serde_json::json!({"version":1,"timestamp_ms":10,"cpu":null,"memory":null,"root_disk":null,"volumes":null,"load_average":null,"network":null,"battery":null,"collector_resources":null})).unwrap()
    }
    #[test]
    fn deltas_reject_reorder_and_unknown_groups() {
        let mut encoder = Encoder::default();
        let mut decoder = Decoder::default();
        let mut sample = snapshot();
        let full = encoder.encode(1, &sample).unwrap();
        assert_eq!(decoder.decode(&full).unwrap().timestamp_ms, 10);
        sample.timestamp_ms = 20;
        let delta = encoder.encode(3, &sample).unwrap();
        assert!(delta.len() < full.len());
        assert_eq!(decoder.decode(&delta).unwrap().timestamp_ms, 20);
        assert!(decoder.decode(&delta).is_err());
        assert!(Decoder::default().decode(&delta).is_err());
        let corrupt=br#"{"version":2,"sequence":4,"base":3,"snapshot":null,"patch":{"private_key":"not-allowed"}}"#;
        assert!(decoder.decode(corrupt).is_err());
    }
}
