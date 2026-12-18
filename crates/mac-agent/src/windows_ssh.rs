//! Explicit owner-run native setup for stock Windows OpenSSH. Never changes
//! PowerShell execution policy, firewall, VPN, existing SSH or user profiles.
use anyhow::Result;
#[cfg(windows)]
mod platform {
    use anyhow::{Context, Result, ensure};
    use base64::{Engine, engine::general_purpose::STANDARD};
    use sha2::{Digest, Sha256};
    use std::{
        fs,
        io::{Read, Write},
        net::TcpListener,
        os::windows::fs::MetadataExt,
        path::{Path, PathBuf},
        process::Command,
    };
    const ARCHIVE_SHA: &str = "b67ff8becd203502190ec42ac7787c24c2cd3325ed7700485fe7a1c83d2a7957";
    const PROGRAM: &str = r"C:\Program Files\ORIUM OpenSSH";
    const DATA: &str = r"C:\ProgramData\ORIUM";
    const PS: &str = r"C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe";
    const SC: &str = r"C:\Windows\System32\sc.exe";
    fn bounded(mut command: Command) -> Result<std::process::Output> {
        use std::{
            process::Stdio,
            time::{Duration, Instant},
        };
        let mut child = command
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()?;
        let deadline = Instant::now() + Duration::from_secs(60);
        let status = loop {
            if let Some(status) = child.try_wait()? {
                break status;
            }
            if Instant::now() >= deadline {
                let _ = child.kill();
                let _ = child.wait();
                anyhow::bail!("setup operation timed out; dedicated files preserved for review");
            }
            std::thread::sleep(Duration::from_millis(20));
        };
        let mut stdout = Vec::new();
        let mut stderr = Vec::new();
        child
            .stdout
            .take()
            .context("setup stdout unavailable")?
            .take(16385)
            .read_to_end(&mut stdout)?;
        child
            .stderr
            .take()
            .context("setup stderr unavailable")?
            .take(16385)
            .read_to_end(&mut stderr)?;
        ensure!(
            stdout.len() <= 16384 && stderr.len() <= 16384,
            "setup diagnostic size refused"
        );
        Ok(std::process::Output {
            status,
            stdout,
            stderr,
        })
    }
    fn command(binary: &Path, args: &[&str]) -> Result<Vec<u8>> {
        let mut child = Command::new(binary);
        child.args(args);
        let output = bounded(child).context("setup tool unavailable")?;
        ensure!(
            output.status.success(),
            "setup step {} {} failed (exit {:?}); dedicated files preserved for review",
            binary.file_name().unwrap_or_default().to_string_lossy(),
            args.first().copied().unwrap_or(""),
            output.status.code()
        );
        Ok(output.stdout)
    }
    fn plain(path: &Path, directory: bool) -> Result<()> {
        let meta = fs::symlink_metadata(path)?;
        ensure!(
            meta.file_attributes() & 0x400 == 0
                && !meta.file_type().is_symlink()
                && (if directory {
                    meta.is_dir()
                } else {
                    meta.is_file()
                }),
            "reparse/nonregular setup path refused"
        );
        Ok(())
    }
    fn protect(path: &Path, readers: bool) -> Result<()> {
        let path = path.to_str().context("invalid protected path")?;
        let mut args = vec![
            path,
            "/inheritance:r",
            "/grant:r",
            "*S-1-5-18:(OI)(CI)F",
            "*S-1-5-32-544:(OI)(CI)F",
        ];
        if readers {
            args.push("*S-1-5-32-545:(OI)(CI)RX");
        }
        command(Path::new(r"C:\Windows\System32\icacls.exe"), &args)?;
        command(
            Path::new(r"C:\Windows\System32\icacls.exe"),
            &[path, "/setowner", "*S-1-5-32-544"],
        )?;
        plain(Path::new(path), true)?;
        ensure!(
            fs::read_dir(path)?.next().is_none(),
            "new protected directory was not empty"
        );
        Ok(())
    }
    fn directory(path: &Path, readers: bool) -> Result<()> {
        fs::create_dir(path)?;
        protect(path, readers)
    }
    fn new_file(path: &Path, bytes: &[u8]) -> Result<()> {
        let mut file = fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(path)?;
        file.write_all(bytes)?;
        file.sync_all()?;
        Ok(())
    }
    fn audit(script: &str, user: &str, program: Option<&Path>) -> Result<Vec<u8>> {
        let mut child = Command::new(PS);
        child.args(["-NoProfile", "-NonInteractive", "-Command", script]);
        child.env("ORIUM_SETUP_USER", user);
        if let Some(program) = program {
            child.env("ORIUM_SETUP_PROGRAM", program);
        }
        let result = bounded(child)?;
        ensure!(
            result.status.success() && result.stdout.len() <= 16384 && result.stderr.len() <= 16384,
            "read-only Windows signature/account audit rejected setup"
        );
        Ok(result.stdout)
    }
    pub fn run(archive: &Path, key: &str, user: &str, apply: bool) -> Result<()> {
        ensure!(
            !user.is_empty()
                && user.len() <= 32
                && user
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b"_.-".contains(&b)),
            "supported local account required"
        );
        let parts: Vec<_> = key.split(' ').collect();
        ensure!(
            parts.len() == 2 && parts[0] == "ssh-ed25519" && parts[1].len() == 68,
            "public Ed25519 key required"
        );
        let blob = STANDARD.decode(parts[1])?;
        ensure!(
            blob.len() == 51 && blob.starts_with(b"\0\0\0\x0bssh-ed25519\0\0\0\x20"),
            "invalid public key"
        );
        plain(archive, false)?;
        ensure!(
            fs::metadata(archive)?.len() <= 8 * 1024 * 1024,
            "archive too large"
        );
        let mut bytes = Vec::new();
        fs::File::open(archive)?
            .take(8 * 1024 * 1024 + 1)
            .read_to_end(&mut bytes)?;
        ensure!(
            format!("{:x}", Sha256::digest(&bytes)) == ARCHIVE_SHA,
            "official archive SHA256 mismatch"
        );
        let mut service_audit = Command::new(SC);
        service_audit.args(["query", "sshd"]);
        let absent = bounded(service_audit)?;
        ensure!(
            absent.status.code() == Some(1060),
            "existing SSH service or service audit error; nothing overwritten"
        );
        drop(TcpListener::bind("127.0.0.1:19232").context("loopback SSH port already occupied")?);
        let root = PathBuf::from(PROGRAM);
        let data_root = PathBuf::from(DATA);
        ensure!(
            !root.try_exists()? && !data_root.try_exists()?,
            "dedicated destination already exists; manual review required"
        );
        plain(Path::new(r"C:\Program Files"), true)?;
        plain(Path::new(r"C:\ProgramData"), true)?;
        let info = audit(
            r#"$ErrorActionPreference='Stop';$i=[Security.Principal.WindowsIdentity]::GetCurrent();$p=New-Object Security.Principal.WindowsPrincipal($i);$u=Get-LocalUser -Name $env:ORIUM_SETUP_USER;if(-not $u.Enabled -or $u.SID.Value -ne $i.User.Value){exit 2};[pscustomobject]@{admin=$p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator);expiry=[DateTime]::UtcNow.AddDays(30).ToString("yyyyMMddHHmmss'Z'")}|ConvertTo-Json -Compress"#,
            user,
            None,
        )?;
        let info: serde_json::Value = serde_json::from_slice(&info)?;
        let expiry = info["expiry"].as_str().context("expiry unavailable")?;
        ensure!(
            expiry.len() == 15
                && expiry.ends_with('Z')
                && expiry[..14].bytes().all(|b| b.is_ascii_digit()),
            "invalid expiry"
        );
        if !apply {
            println!(
                "Review passed. Native setup would create only dedicated loopback sshd and protected files. No changes made."
            );
            return Ok(());
        }
        ensure!(
            info["admin"] == true,
            "run this approved installation as the same user in an elevated terminal"
        );
        directory(&root, true)?;
        let version = root.join("10.4.0.0p1-Preview");
        directory(&version, true)?;
        let copied = version.join("official.zip");
        new_file(&copied, &bytes)?;
        drop(bytes);
        command(
            Path::new(r"C:\Windows\System32\tar.exe"),
            &[
                "-xf",
                copied.to_str().unwrap(),
                "-C",
                version.to_str().unwrap(),
            ],
        )?;
        let program = version.join("OpenSSH-Win64");
        plain(&program, true)?;
        // Read-only Authenticode validation, not execution of a .ps1 installer.
        audit(
            r#"$ErrorActionPreference='Stop';$f=@(Get-ChildItem -LiteralPath $env:ORIUM_SETUP_PROGRAM -File|Where-Object {$_.Extension -in @('.exe','.dll')});if($f.Count -lt 5){exit 3};foreach($x in $f){$s=Get-AuthenticodeSignature -LiteralPath $x.FullName;if($s.Status -ne 'Valid' -or $s.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation(?:,|$)'){exit 4}};Write-Output 'Microsoft signatures verified'"#,
            user,
            Some(&program),
        )?;
        directory(&data_root, false)?;
        let data = data_root.join("SSH");
        directory(&data, false)?;
        let keygen = program.join("ssh-keygen.exe");
        let sshd = program.join("sshd.exe");
        let host = data.join("ssh_host_ed25519_key");
        command(
            &keygen,
            &[
                "-q",
                "-t",
                "ed25519",
                "-N",
                "",
                "-f",
                host.to_str().unwrap(),
            ],
        )?;
        new_file(&data.join("authorized_keys"),format!("expiry-time=\"{expiry}\",from=\"127.0.0.1\",no-agent-forwarding,no-X11-forwarding {key} orium-windows-owner\n").as_bytes())?;
        let config = data.join("sshd_config");
        let host = host.to_str().unwrap().replace('\\', "/");
        let path = data.to_str().unwrap().replace('\\', "/");
        let config_text = format!(
            "Port 19232\nAddressFamily inet\nListenAddress 127.0.0.1\nHostKey \"{host}\"\nPidFile {path}/sshd.pid\nAuthorizedKeysFile {path}/authorized_keys\nPubkeyAuthentication yes\nAuthenticationMethods publickey\nPasswordAuthentication no\nKbdInteractiveAuthentication no\nPermitEmptyPasswords no\nStrictModes yes\nAllowUsers {}\nAllowAgentForwarding no\nX11Forwarding no\nAllowTcpForwarding local\nSubsystem sftp internal-sftp\nPermitOpen 127.0.0.1:8000\nGatewayPorts no\nPermitTunnel no\nMaxAuthTries 3\nMaxSessions 8\nMaxStartups 4:30:8\nLoginGraceTime 20\nClientAliveInterval 15\nClientAliveCountMax 3\nLogLevel ERROR\n",
            user.to_ascii_lowercase()
        );
        new_file(&config, config_text.as_bytes())?;
        command(&sshd, &["-t", "-f", config.to_str().unwrap()])?;
        let effective = command(&sshd, &["-T", "-f", config.to_str().unwrap()])?;
        let effective = String::from_utf8(effective)?.to_ascii_lowercase();
        ensure!(
            effective
                .lines()
                .filter(|v| v.starts_with("listenaddress "))
                .collect::<Vec<_>>()
                == ["listenaddress 127.0.0.1:19232"]
                && effective.lines().any(|v| v == "passwordauthentication no"),
            "SSH policy verification failed"
        );
        let command_line = format!("\"{}\" -f \"{}\"", sshd.display(), config.display());
        command(
            Path::new(SC),
            &[
                "create",
                "sshd",
                "binPath=",
                &command_line,
                "start=",
                "auto",
                "DisplayName=",
                "ORIUM dedicated loopback OpenSSH",
            ],
        )?;
        let result = (|| -> Result<()> {
            command(
                Path::new(SC),
                &[
                    "privs",
                    "sshd",
                    "SeAssignPrimaryTokenPrivilege/SeTcbPrivilege/SeBackupPrivilege/SeRestorePrivilege/SeImpersonatePrivilege",
                ],
            )?;
            command(
                Path::new(SC),
                &[
                    "failure",
                    "sshd",
                    "reset=",
                    "60",
                    "actions=",
                    "restart/3000/restart/10000",
                ],
            )?;
            command(Path::new(SC), &["start", "sshd"])?;
            std::thread::sleep(std::time::Duration::from_secs(2));
            audit(
                r#"$ErrorActionPreference='Stop';$s=Get-CimInstance Win32_Service -Filter "Name='sshd'";$l=@(Get-NetTCPConnection -State Listen|Where-Object {$_.OwningProcess -eq $s.ProcessId});if($s.State -ne 'Running' -or $l.Count -ne 1 -or $l[0].LocalAddress -ne '127.0.0.1' -or $l[0].LocalPort -ne 19232){exit 5};Write-Output 'Exact loopback listener verified'"#,
                user,
                None,
            )?;
            Ok(())
        })();
        if result.is_err() {
            let _ = command(Path::new(SC), &["stop", "sshd"]);
            let _ = command(Path::new(SC), &["delete", "sshd"]);
            return result.context("new service rolled back; dedicated files retained");
        }
        let fingerprint = command(
            &keygen,
            &[
                "-lf",
                data.join("ssh_host_ed25519_key.pub").to_str().unwrap(),
                "-E",
                "sha256",
            ],
        )?;
        print!("{}", String::from_utf8(fingerprint)?);
        println!(
            "Dedicated stock SSH verified on 127.0.0.1:19232; key expires {expiry}. Execution policy, firewall, VPN, PATH and existing profiles unchanged."
        );
        Ok(())
    }
}
#[cfg(windows)]
pub fn run(archive: &std::path::Path, key: &str, user: &str, apply: bool) -> Result<()> {
    platform::run(archive, key, user, apply)
}
#[cfg(not(windows))]
pub fn run(_: &std::path::Path, _: &str, _: &str, _: bool) -> Result<()> {
    anyhow::bail!("native SSH setup requires Windows")
}
