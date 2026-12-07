//! Public failure categories only. Never return captured stderr/configuration.
use std::fmt;
#[derive(Debug)]
pub struct Failure(pub &'static str);
impl fmt::Display for Failure {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.0)
    }
}
impl std::error::Error for Failure {}
impl Failure {
    pub fn classify(stderr: &[u8], status: u32) -> Self {
        let text = zeroize::Zeroizing::new(
            String::from_utf8_lossy(&stderr[..stderr.len().min(4096)]).to_ascii_lowercase(),
        );
        Self(
            if text.contains("operation not permitted") || text.contains("permission denied") {
                "permission_denied"
            } else if text.contains("cannot change to") && text.contains("no such file") {
                "path_missing"
            } else if text.contains("not a git repository") {
                "not_repository"
            } else if text.contains("dubious ownership") || text.contains("unsafe repository") {
                "ownership_refused"
            } else if text.contains("does not have any commits yet")
                || text.contains("bad default revision")
            {
                "empty_history"
            } else if text.contains("invalid active developer path")
                || text.contains("xcode license")
            {
                "developer_tools"
            } else if status == 127 {
                "command_missing"
            } else {
                "command_failed"
            },
        )
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn error_categories_never_expose_original_paths_or_stderr() {
        let error = Failure::classify(
            b"fatal: cannot change to '/private/example': Operation not permitted",
            128,
        );
        assert_eq!(error.to_string(), "permission_denied");
        assert_eq!(
            Failure::classify(b"not a git repository", 128).0,
            "not_repository"
        );
        assert_eq!(
            Failure::classify(
                b"fatal: cannot change to '/private/example': No such file or directory",
                128
            )
            .0,
            "path_missing"
        );
        assert_eq!(
            Failure::classify(b"arbitrary untrusted configuration value", 1).0,
            "command_failed"
        );
    }
}
