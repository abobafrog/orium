//! Bounded numeric projection. No commands, paths, process names or credentials.
use crate::Snapshot;
use anyhow::{Result, ensure};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct SeriesPoint {
    pub timestamp_ms: u64,
    pub resolution_seconds: u32,
    pub minimum: f64,
    pub average: f64,
    pub maximum: f64,
    pub samples: u64,
}
pub fn valid_key(key: &str) -> bool {
    key.as_bytes().first().is_some_and(u8::is_ascii_alphabetic)
        && key.len() <= 160
        && key
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || b"._-".contains(&c))
}
// A UUID is a component of "volumes.<uuid>.<field>". Only the complete
// metric name must start with a letter.
fn valid_volume_uuid(id: &str) -> bool {
    id.len() == 36
        && id.bytes().enumerate().all(|(i, byte)| match i {
            8 | 13 | 18 | 23 => byte == b'-',
            _ => byte.is_ascii_hexdigit(),
        })
}

pub fn values(snapshot: &Snapshot) -> Result<BTreeMap<String, f64>> {
    snapshot.validate()?;
    let mut result = BTreeMap::new();
    fn walk(key: &str, value: &serde_json::Value, out: &mut BTreeMap<String, f64>) -> Result<()> {
        ensure!(out.len() <= 2048, "too many numeric metrics");
        match value {
            serde_json::Value::Number(n) => {
                if let Some(n) = n.as_f64().filter(|v| v.is_finite()) {
                    ensure!(valid_key(key), "invalid metric key");
                    out.insert(key.into(), n);
                }
            }
            serde_json::Value::Bool(b) => {
                out.insert(key.into(), if *b { 1.0 } else { 0.0 });
            }
            serde_json::Value::Object(fields) => {
                for (name, value) in fields {
                    if ![
                        "version",
                        "timestamp_ms",
                        "pid",
                        "id",
                        "index",
                        "start_time_us",
                    ]
                    .contains(&name.as_str())
                    {
                        walk(&format!("{key}.{name}"), value, out)?;
                    }
                }
            }
            serde_json::Value::Array(items) => {
                for (i, value) in items.iter().take(128).enumerate() {
                    walk(&format!("{key}.{i}"), value, out)?;
                }
            }
            _ => {}
        }
        Ok(())
    }
    let value = serde_json::to_value(snapshot)?;
    for (key, value) in value.as_object().unwrap() {
        match key.as_str() {
            "version" | "timestamp_ms" => {}
            "volumes" => {
                if let Some(volumes) = &snapshot.volumes {
                    for volume in volumes {
                        if let Some(id) = &volume.persistent_id {
                            ensure!(valid_volume_uuid(id), "invalid volume identity");
                            walk(
                                &format!("volumes.{id}"),
                                &serde_json::to_value(volume)?,
                                &mut result,
                            )?;
                        }
                    }
                }
            }
            "network" => {
                if let Some(interfaces) = &snapshot.network {
                    for interface in interfaces {
                        walk(
                            &format!("network.{}", interface.name),
                            &serde_json::to_value(interface)?,
                            &mut result,
                        )?;
                    }
                }
            }
            "disk_io" => {
                if let Some(devices) = &snapshot.disk_io {
                    for device in devices {
                        walk(
                            &format!("disk_io.{}", device.id),
                            &serde_json::to_value(device)?,
                            &mut result,
                        )?;
                    }
                }
            }
            _ => walk(key, value, &mut result)?,
        }
    }
    // Mount paths are excluded; volumes are keyed only by public persistent UUID.
    if let Some(level) = snapshot.memory.as_ref().and_then(|v| v.pressure.as_deref()) {
        result.insert(
            "memory.pressure_level".into(),
            match level {
                "critical" => 2.0,
                "warning" => 1.0,
                _ => 0.0,
            },
        );
    }
    Ok(result)
}

#[derive(Serialize, Deserialize)]
pub struct ExportRow {
    pub metric: String,
    pub point: SeriesPoint,
}
