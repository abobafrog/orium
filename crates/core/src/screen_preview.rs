//! One bounded JPEG frame over pinned SSH; never a public image endpoint.
use anyhow::{Result, ensure};
use base64::{Engine, engine::general_purpose::STANDARD};
use serde::{Deserialize, Serialize};
#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct Frame {
    version: u8,
    #[serde(skip_serializing_if = "Option::is_none")]
    error: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    width: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    height: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    timestamp_ms: Option<u64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    jpeg: Option<String>,
}
pub fn validate(text: &str) -> Result<String> {
    ensure!(text.len() <= 48 * 1024, "screen frame too large");
    let value: Frame = serde_json::from_str(text)?;
    ensure!(value.version == 1, "unsupported screen version");
    if let Some(error) = &value.error {
        ensure!(
            [
                "owner_disabled",
                "permission_denied",
                "unsupported_platform",
                "no_display",
                "capture_failed",
                "content_too_large",
                "invalid_request"
            ]
            .contains(&error.as_str())
                && value.jpeg.is_none()
                && value.width.is_none()
                && value.height.is_none()
                && value.timestamp_ms.is_none(),
            "invalid screen error frame"
        );
    } else {
        ensure!(
            value.width.is_some_and(|n| (1..=960).contains(&n))
                && value.height.is_some_and(|n| (1..=960).contains(&n))
                && value.timestamp_ms.is_some_and(|n| n > 0),
            "invalid screen dimensions/time"
        );
        let encoded = value
            .jpeg
            .as_deref()
            .ok_or_else(|| anyhow::anyhow!("screen JPEG missing"))?;
        ensure!(encoded.len() <= 43692, "screen JPEG too large");
        let bytes = STANDARD.decode(encoded)?;
        ensure!(
            (4..=32768).contains(&bytes.len())
                && bytes.starts_with(&[255, 216])
                && bytes.ends_with(&[255, 217]),
            "invalid JPEG envelope"
        );
    }
    Ok(serde_json::to_string(&value)?)
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn bounds_and_denials_cannot_be_substituted_for_a_frame() {
        assert!(validate(r#"{"version":1,"error":"owner_disabled"}"#).is_ok());
        assert!(validate(r#"{"version":1,"error":"owner_disabled","jpeg":"abcd"}"#).is_err());
        assert!(validate(r#"{"version":1,"error":"other"}"#).is_err());
        assert!(
            validate(
                r#"{"version":1,"width":10000,"height":1,"timestamp_ms":1,"jpeg":"/9j/2Q=="}"#
            )
            .is_err()
        );
        assert!(
            validate(r#"{"version":1,"width":1,"height":1,"timestamp_ms":1,"jpeg":"/9j/2Q=="}"#)
                .is_ok()
        );
        assert!(validate(&"x".repeat(49153)).is_err());
        assert!(validate(r#"{"version":1,"error":"owner_disabled","command":"other"}"#).is_err());
    }
}
