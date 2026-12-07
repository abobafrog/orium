//! Read-only repository inventory. No hooks, index refresh, pager or lazy fetch.
use anyhow::{Result, ensure};
use base64::{Engine as _, engine::general_purpose::STANDARD};
use serde::{Deserialize, Serialize};
#[derive(Clone, Copy, Deserialize, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Kind {
    Status,
    History,
    Diff,
    StagedDiff,
}
#[derive(Clone, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct Query {
    pub path: String,
    pub kind: Kind,
    #[serde(default)]
    pub file: Option<String>,
}
#[derive(Serialize)]
struct File {
    index: String,
    working: String,
    path: String,
    previous_path: Option<String>,
}
#[derive(Serialize)]
struct Commit {
    hash: String,
    timestamp: u64,
    subject: String,
}
impl Query {
    pub fn command(&self) -> Result<String> {
        let direct = self.direct_command()?;
        let request = STANDARD.encode(serde_json::to_vec(self)?);
        Ok(format!(
            "if test \"$(/usr/bin/uname -s)\" = Darwin && test -x \"$HOME/Library/Application Support/ORIUM/bin/orium-git\"; then \"$HOME/Library/Application Support/ORIUM/bin/orium-git\" request '{request}'; else {direct}; fi"
        ))
    }
    fn direct_command(&self) -> Result<String> {
        ensure!(
            self.path.starts_with('/')
                && self.path.len() <= 1024
                && !self.path.chars().any(char::is_control)
                && !self.path.split('/').any(|p| p == ".."),
            "invalid repository path"
        );
        let path = format!("'{}'", self.path.replace('\'', "'\\''"));
        let operation = match self.kind {
            Kind::Status => {
                "status --porcelain=v1 --branch -z --untracked-files=no --ignore-submodules=all"
            }
            Kind::History => {
                "log -n 12 -z --no-show-signature --no-notes --no-decorate --format='%H%x00%ct%x00%s' --"
            }
            Kind::Diff => {
                "diff --no-ext-diff --no-textconv --no-color --no-renames --ignore-submodules=all --"
            }
            Kind::StagedDiff => {
                "diff --cached --no-ext-diff --no-textconv --no-color --no-renames --ignore-submodules=all --"
            }
        };
        let command = if matches!(self.kind, Kind::Diff | Kind::StagedDiff) {
            let file = self
                .file
                .as_deref()
                .ok_or_else(|| anyhow::anyhow!("file required"))?;
            ensure!(
                !file.is_empty()
                    && file.len() <= 2048
                    && !file.starts_with('/')
                    && !file.chars().any(char::is_control)
                    && !file.split('/').any(|p| p == ".."),
                "invalid diff path"
            );
            format!("{operation} '{}'", file.replace('\'', "'\\''"))
        } else {
            ensure!(self.file.is_none(), "unexpected Git file");
            operation.into()
        };

        let base = format!(
            "LC_ALL=C GIT_OPTIONAL_LOCKS=0 GIT_TERMINAL_PROMPT=0 GIT_NO_LAZY_FETCH=1 /usr/bin/git --literal-pathspecs --no-optional-locks --no-pager -c core.fsmonitor=false -c core.hooksPath=/dev/null -c log.showSignature=false -C {path}"
        );
        if !matches!(self.kind, Kind::History) {
            Ok(format!(
                "if {base} config --includes --name-only --get-regexp '^filter\\..*\\.(clean|process|smudge)$' >/dev/null; then /usr/bin/printf '@external_filters\\000'; else git_status=$?; test \"$git_status\" -eq 1 || exit \"$git_status\"; {base} {command}; fi"
            ))
        } else {
            Ok(format!("{base} {command}"))
        }
    }
    pub fn parse(&self, bytes: &[u8]) -> Result<String> {
        if let Some(packet) = bytes.strip_prefix(b"@orium_git_v1\n") {
            ensure!(packet.len() <= 45000, "Git broker output too large");
            #[derive(Deserialize)]
            #[serde(deny_unknown_fields)]
            struct Reply {
                version: u8,
                stdout: Option<String>,
                error_code: Option<String>,
            }
            let reply: Reply = serde_json::from_slice(packet)?;
            ensure!(reply.version == 1, "unknown Git broker version");
            if let Some(code) = reply.error_code {
                ensure!(
                    reply.stdout.is_none()
                        && [
                            "repository_not_allowed",
                            "host_access_unavailable",
                            "permission_denied",
                            "not_repository",
                            "ownership_refused",
                            "empty_history",
                            "command_missing",
                            "command_failed",
                            "output_limit",
                            "timeout",
                            "query_rejected"
                        ]
                        .contains(&code.as_str()),
                    "invalid Git broker error"
                );
                return Ok(
                    serde_json::json!({"version":1,"kind":self.kind,"error_code":code}).to_string(),
                );
            }
            let data = STANDARD.decode(
                reply
                    .stdout
                    .ok_or_else(|| anyhow::anyhow!("missing Git broker data"))?,
            )?;
            ensure!(
                data.len() <= 32768 && !data.starts_with(b"@orium_git_v1"),
                "invalid Git broker data"
            );
            return self.parse(&data);
        }
        ensure!(bytes.len() <= 32768, "Git output too large");
        if !matches!(self.kind, Kind::History) && bytes == b"@external_filters\0" {
            return Ok(serde_json::json!({"version":1,"kind":self.kind,"blocked_reason":"external_filters","file":self.file}).to_string());
        }
        let mut records = bytes.split(|b| *b == 0);
        let value = match self.kind {
            Kind::Diff | Kind::StagedDiff => {
                let text = std::str::from_utf8(bytes)?;
                ensure!(!text.contains('\0'), "invalid diff text");
                serde_json::json!({"version":1,"kind":self.kind,"file":self.file,"diff":text})
            }
            Kind::Status => {
                let branch = std::str::from_utf8(
                    records
                        .next()
                        .ok_or_else(|| anyhow::anyhow!("branch missing"))?,
                )?;
                ensure!(
                    branch.starts_with("## ") && branch.len() <= 1024,
                    "invalid Git branch record"
                );
                let mut files = Vec::new();
                let mut count = 0;
                while let Some(record) = records.next() {
                    if record.is_empty() {
                        continue;
                    }
                    ensure!(
                        record.len() >= 4
                            && record[2] == b' '
                            && record[..2].iter().all(|b| b" MADRCU?!".contains(b)),
                        "invalid Git status"
                    );
                    let path = std::str::from_utf8(&record[3..])?;
                    ensure!(path.len() <= 2048, "Git filename too large");
                    let previous = if record[..2].iter().any(|b| b"RC".contains(b)) {
                        let old = std::str::from_utf8(
                            records
                                .next()
                                .ok_or_else(|| anyhow::anyhow!("rename missing source"))?,
                        )?;
                        ensure!(
                            !old.is_empty() && old.len() <= 2048,
                            "invalid rename source"
                        );
                        Some(old.to_owned())
                    } else {
                        None
                    };
                    count += 1;
                    if files.len() < 64 {
                        files.push(File {
                            index: char::from(record[0]).to_string(),
                            working: char::from(record[1]).to_string(),
                            path: path.into(),
                            previous_path: previous,
                        });
                    }
                }
                serde_json::json!({"version":1,"kind":"status","branch":&branch[3..],"files":files,"total_files":count,"truncated":count>64,"untracked_included":false})
            }
            Kind::History => {
                let mut commits = Vec::new();
                while let Some(hash) = records.next() {
                    if hash.is_empty() {
                        continue;
                    }
                    ensure!(
                        commits.len() < 12
                            && [40, 64].contains(&hash.len())
                            && hash.iter().all(u8::is_ascii_hexdigit),
                        "invalid Git commit hash"
                    );
                    let timestamp = std::str::from_utf8(
                        records
                            .next()
                            .ok_or_else(|| anyhow::anyhow!("commit time missing"))?,
                    )?
                    .parse::<u64>()?;
                    let subject = std::str::from_utf8(
                        records
                            .next()
                            .ok_or_else(|| anyhow::anyhow!("commit subject missing"))?,
                    )?;
                    ensure!(subject.len() <= 4096, "commit subject too large");
                    commits.push(Commit {
                        hash: std::str::from_utf8(hash)?.into(),
                        timestamp,
                        subject: subject.into(),
                    });
                }
                serde_json::json!({"version":1,"kind":"history","commits":commits})
            }
        };
        let text = serde_json::to_string(&value)?;
        ensure!(
            serde_json::to_vec(&text)?.len() <= 60000,
            "Git reply exceeds ABI bound"
        );
        Ok(text)
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn broker_envelopes_keep_root_denial_and_bound_decoded_output() -> Result<()> {
        let q = Query {
            path: "/selected/repository".into(),
            kind: Kind::Status,
            file: None,
        };
        let encode = |value: serde_json::Value| format!("@orium_git_v1\n{value}").into_bytes();
        let reply = q.parse(&encode(
            serde_json::json!({"version":1,"stdout":STANDARD.encode(b"## main\0")}),
        ))?;
        assert_eq!(
            serde_json::from_str::<serde_json::Value>(&reply)?["total_files"],
            0
        );
        let reply = q.parse(&encode(
            serde_json::json!({"version":1,"error_code":"repository_not_allowed"}),
        ))?;
        assert_eq!(
            serde_json::from_str::<serde_json::Value>(&reply)?["error_code"],
            "repository_not_allowed"
        );
        assert!(
            q.parse(&encode(
                serde_json::json!({"version":1,"stdout":STANDARD.encode(b"@orium_git_v1\n{}")})
            ))
            .is_err()
        );
        assert!(
            q.parse(&encode(
                serde_json::json!({"version":1,"stdout":STANDARD.encode(vec![b'x';32769])})
            ))
            .is_err()
        );
        assert!(
            q.parse(&encode(
                serde_json::json!({"version":1,"error_code":"untrusted error text"})
            ))
            .is_err()
        );
        assert!(q.command()?.contains("orium-git"));
        Ok(())
    }
    #[test]
    fn porcelain_keeps_rename_order_and_literal_newlines() -> Result<()> {
        let q = Query {
            path: "/project".into(),
            kind: Kind::Status,
            file: None,
        };
        let text = q.parse(b"## main\0R  new name\0old name\0 M line\nname\0")?;
        let v: serde_json::Value = serde_json::from_str(&text)?;
        assert_eq!(v["files"][0]["path"], "new name");
        assert_eq!(v["files"][0]["previous_path"], "old name");
        assert_eq!(v["files"][1]["path"], "line\nname");
        assert!(!v["untracked_included"].as_bool().unwrap());
        assert!(q.parse(b"not porcelain").is_err());
        Ok(())
    }
    #[test]
    fn real_git_read_only_uses_literal_path_and_never_invokes_fsmonitor() -> Result<()> {
        use std::{fs, process::Command};
        let root = tempfile::tempdir()?;
        let repo = root.path().join("repo ' $(touch marker)");
        fs::create_dir(&repo)?;
        let git = |args: &[&str]| -> Result<()> {
            ensure!(
                Command::new("/usr/bin/git")
                    .env("GIT_CONFIG_NOSYSTEM", "1")
                    .env("GIT_CONFIG_GLOBAL", "/dev/null")
                    .arg("-C")
                    .arg(&repo)
                    .args(args)
                    .status()?
                    .success(),
                "fixture Git failed"
            );
            Ok(())
        };
        git(&["init", "-q"])?;
        fs::write(repo.join("tracked"), "one")?;
        git(&["add", "tracked"])?;
        git(&[
            "-c",
            "user.name=Fixture",
            "-c",
            "user.email=fixture@example.test",
            "commit",
            "-q",
            "-m",
            "test subject",
        ])?;
        fs::write(repo.join("second"), "second commit")?;
        git(&["add", "second"])?;
        git(&[
            "-c",
            "user.name=Fixture",
            "-c",
            "user.email=fixture@example.test",
            "commit",
            "-q",
            "-m",
            "test subject",
        ])?;
        fs::write(repo.join("tracked"), "two")?;
        let hook = root.path().join("forbidden-hook");
        fs::write(&hook, "#!/bin/sh\ntouch marker\n")?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            fs::set_permissions(&hook, fs::Permissions::from_mode(0o700))?;
        }
        git(&["config", "core.fsmonitor", hook.to_str().unwrap()])?;
        let index_before = fs::read(repo.join(".git/index"))?;
        for kind in [Kind::Status, Kind::History] {
            let q = Query {
                path: repo.to_str().unwrap().into(),
                kind,
                file: None,
            };
            let output = Command::new("/bin/sh")
                .env("GIT_CONFIG_NOSYSTEM", "1")
                .env("GIT_CONFIG_GLOBAL", "/dev/null")
                .arg("-c")
                .arg(q.direct_command()?)
                .current_dir(root.path())
                .output()?;
            ensure!(output.status.success(), "read-only Git command failed");
            let v: serde_json::Value = serde_json::from_str(&q.parse(&output.stdout)?)?;
            match kind {
                Kind::Status => assert_eq!(v["total_files"], 1),
                Kind::History => {
                    assert_eq!(v["commits"][0]["subject"], "test subject");
                    assert_eq!(v["commits"].as_array().unwrap().len(), 2);
                }
                _ => unreachable!(),
            }
        }
        let diff = Query {
            path: repo.to_str().unwrap().into(),
            kind: Kind::Diff,
            file: Some("tracked".into()),
        };
        let output = Command::new("/bin/sh")
            .env("GIT_CONFIG_NOSYSTEM", "1")
            .env("GIT_CONFIG_GLOBAL", "/dev/null")
            .arg("-c")
            .arg(diff.direct_command()?)
            .output()?;
        ensure!(output.status.success(), "real diff failed");
        let patch: serde_json::Value = serde_json::from_str(&diff.parse(&output.stdout)?)?;
        ensure!(
            patch["diff"].as_str().unwrap().contains("+two"),
            "diff omitted working changes"
        );
        git(&["config", "filter.external.clean", "touch marker"])?;
        fs::write(
            repo.join(".git/info/attributes"),
            "tracked filter=external\n",
        )?;
        let query = Query {
            path: repo.to_str().unwrap().into(),
            kind: Kind::Status,
            file: None,
        };
        let output = Command::new("/bin/sh")
            .env("GIT_CONFIG_NOSYSTEM", "1")
            .env("GIT_CONFIG_GLOBAL", "/dev/null")
            .arg("-c")
            .arg(query.direct_command()?)
            .current_dir(root.path())
            .output()?;
        ensure!(output.status.success(), "filter refusal failed");
        let blocked: serde_json::Value = serde_json::from_str(&query.parse(&output.stdout)?)?;
        assert_eq!(blocked["blocked_reason"], "external_filters");
        assert_eq!(fs::read(repo.join(".git/index"))?, index_before);
        assert!(!root.path().join("marker").exists());
        assert!(!repo.join("marker").exists());
        assert!(
            Query {
                path: "/project/../private".into(),
                kind: Kind::Status,
                file: None,
            }
            .command()
            .is_err()
        );
        assert!(
            Query {
                path: "/project\ncommand".into(),
                kind: Kind::Status,
                file: None,
            }
            .command()
            .is_err()
        );
        Ok(())
    }
}

#[cfg(test)]
mod public_checkout_probe {
    use super::*;
    #[test]
    #[ignore = "requires explicit read-only dependency checkout and private output prefix"]
    fn real_public_checkout_matches_wire_schema_in_login_shell() -> Result<()> {
        let path = std::env::var("ORIUM_TEST_GIT_REPOSITORY")?;
        let prefix = std::env::var("ORIUM_TEST_GIT_OUTPUT_PREFIX")?;
        for (kind, suffix) in [(Kind::Status, "status"), (Kind::History, "history")] {
            let query = Query {
                path: path.clone(),
                kind,
                file: None,
            };
            let output = std::process::Command::new("/bin/zsh")
                .arg("-c")
                .arg(query.direct_command()?)
                .output()?;
            ensure!(
                output.status.success(),
                "read-only dependency command failed"
            );
            let json = query.parse(&output.stdout)?;
            use std::io::Write;
            let file = format!("{prefix}-{suffix}.json");
            let mut options = std::fs::OpenOptions::new();
            options.write(true).create_new(true);
            #[cfg(unix)]
            {
                use std::os::unix::fs::OpenOptionsExt;
                options.mode(0o600);
            }
            options.open(file)?.write_all(json.as_bytes())?;
            eprintln!("Read-only Git {suffix} wire reply: {} bytes", json.len());
        }
        Ok(())
    }
}
