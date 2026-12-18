//! Portable foreground Host. Credentials arrive on stdin, never argv/logs.
use anyhow::{Result, bail, ensure};
use tokio_util::sync::CancellationToken;
use zvyaz_mac_agent::host_config::Config;
fn russian(locale: &str) -> bool {
    locale
        .split(['_', '-', '.', '@'])
        .next()
        .is_some_and(|lang| lang.eq_ignore_ascii_case("ru"))
}

fn message<'a>(english: &'a str, ru: &'a str) -> &'a str {
    let locale = ["ORIUM_LANGUAGE", "LC_ALL", "LC_MESSAGES", "LANG"]
        .into_iter()
        .filter_map(|key| std::env::var(key).ok())
        .find(|value| !value.is_empty() && value != "system");
    if locale.as_deref().is_some_and(russian) {
        ru
    } else {
        english
    }
}

#[tokio::main(flavor = "multi_thread", worker_threads = 2)]
async fn main() -> Result<()> {
    let args: Vec<_> = std::env::args().skip(1).collect();
    if args.len() == 4 && ["setup-ssh-review", "setup-ssh-install"].contains(&args[0].as_str()) {
        return zvyaz_mac_agent::windows_ssh::run(
            std::path::Path::new(&args[1]),
            &args[2],
            &args[3],
            args[0] == "setup-ssh-install",
        );
    }
    #[cfg(windows)]
    if args == ["monitor-snapshot"] {
        println!(
            "{}",
            serde_json::to_string(&orium_monitor::windows::collect()?)?
        );
        return Ok(());
    }
    if args == ["gui"] {
        return zvyaz_mac_agent::windows_gui::run();
    }
    if args == ["install"] {
        let path = zvyaz_mac_agent::windows_install::install()?;
        println!(
            "{} {}",
            message("Installed ORIUM Host at", "ORIUM Host установлен в"),
            path.display()
        );
        println!(
            "{}",
            message(
                "Binary only. No service, SSH, firewall, PATH, credentials or VPN settings changed.",
                "Установлен только исполняемый файл. Службы, SSH, брандмауэр, PATH, учётные данные и VPN не изменены."
            )
        );
        println!(
            "{}",
            message(
                "Next: prepare an approved loopback-only SSH endpoint and a separate trusted device profile.",
                "Подготовьте отдельную точку доступа SSH на loopback и профиль доверенного устройства."
            )
        );
        return Ok(());
    }
    if args == ["information"] {
        let capabilities = if cfg!(windows) {
            vec![
                "transport.relay.v1",
                "transport.lan.ssh.v1",
                "monitor.windows.snapshot.v1",
            ]
        } else {
            vec!["transport.relay.v1", "transport.lan.ssh.v1"]
        };
        println!(
            "{}",
            serde_json::json!({"version":1,"operating_system":std::env::consts::OS,"binary_architecture":std::env::consts::ARCH,"host_version":env!("CARGO_PKG_VERSION"),"build_id":zvyaz_mac_agent::windows_install::installation_version(),"capabilities":capabilities})
        );
        return Ok(());
    }
    if args == ["storage-check", "-"] {
        use std::io::Read;
        let mut data = zeroize::Zeroizing::new(Vec::new());
        std::io::stdin().take(4097).read_to_end(&mut data)?;
        ensure!(
            !data.is_empty() && data.len() <= 4096,
            "{}",
            message(
                "bounded nonempty diagnostic input required",
                "Для диагностики нужны непустые данные размером до 4096 байт."
            )
        );
        zvyaz_mac_agent::windows_profile::verify(&data)?;
        println!(
            "{}",
            message(
                "DPAPI current-user roundtrip passed. No file or socket created.",
                "Проверка DPAPI прошла успешно. Файлы и сокеты не создавались."
            )
        );
        return Ok(());
    }
    if args == ["profile-import", "-"] {
        use std::io::Read;
        let mut bytes = zeroize::Zeroizing::new(Vec::new());
        std::io::stdin()
            .take((zvyaz_protocol::CONFIG_LIMIT + 1) as u64)
            .read_to_end(&mut bytes)?;
        ensure!(
            bytes.len() <= zvyaz_protocol::CONFIG_LIMIT,
            "{}",
            message(
                "configuration too large",
                "Слишком большой файл конфигурации."
            )
        );
        let config: Config = serde_json::from_slice(&bytes).map_err(|_| {
            anyhow::anyhow!(
                "{}",
                message("invalid configuration", "Недопустимая конфигурация.")
            )
        })?;
        config.validate()?;
        zvyaz_mac_agent::windows_profile::save(&bytes)?;
        println!(
            "{}",
            message(
                "Profile protected for the current Windows user with DPAPI. No service or SSH setting changed.",
                "Профиль защищён DPAPI для текущего пользователя Windows. Службы и SSH не изменены."
            )
        );
        return Ok(());
    }
    if args == ["profile-check"] {
        let bytes = zvyaz_mac_agent::windows_profile::load()?;
        let config: Config = serde_json::from_slice(&bytes).map_err(|_| {
            anyhow::anyhow!(
                "{}",
                message(
                    "invalid protected profile",
                    "Защищённый профиль недействителен."
                )
            )
        })?;
        config.validate()?;
        println!(
            "{}",
            message(
                "DPAPI profile validated for current user. No sockets or services opened.",
                "Профиль DPAPI проверен для текущего пользователя. Сокеты и службы не открывались."
            )
        );
        return Ok(());
    }
    let saved = args == ["run-saved"] || args == ["--supervised-saved"];
    let credential = args == ["credential-run"];
    let supervised = args == ["--supervised"];
    ensure!(
        supervised
            || credential
            || saved
            || (args.len() == 2 && args[1] == "-" && ["check", "run"].contains(&args[0].as_str())),
        "{}",
        message(
            "usage: orium-host install (Windows) | information | check - | run - (private JSON on stdin)",
            "Использование: orium-host install (Windows) | information | check - | run - (закрытый JSON через stdin)"
        )
    );
    let stop = CancellationToken::new();
    let config: Config = if credential {
        let bytes = zvyaz_mac_agent::systemd_credential::load()?;
        serde_json::from_slice(&bytes).map_err(|_| {
            anyhow::anyhow!(
                "{}",
                message(
                    "invalid systemd Host credential",
                    "Недопустимые учётные данные Host в systemd."
                )
            )
        })?
    } else if saved {
        let bytes = zvyaz_mac_agent::windows_profile::load()?;
        serde_json::from_slice(&bytes).map_err(|_| {
            anyhow::anyhow!(
                "{}",
                message(
                    "invalid protected profile",
                    "Защищённый профиль недействителен."
                )
            )
        })?
    } else if supervised {
        use std::io::Read;
        let mut size = [0; 4];
        std::io::stdin().read_exact(&mut size)?;
        let size = u32::from_le_bytes(size) as usize;
        ensure!(
            size <= zvyaz_protocol::CONFIG_LIMIT,
            "{}",
            message(
                "configuration too large",
                "Слишком большой файл конфигурации."
            )
        );
        let mut bytes = zeroize::Zeroizing::new(vec![0; size]);
        std::io::stdin().read_exact(&mut bytes)?;
        let value = serde_json::from_slice(&bytes).map_err(|_| {
            anyhow::anyhow!(
                "{}",
                message("invalid configuration", "Недопустимая конфигурация.")
            )
        })?;
        let parent = stop.clone();
        std::thread::spawn(move || {
            let _ = std::io::stdin().read(&mut [0; 1]);
            parent.cancel();
        });
        value
    } else {
        zvyaz_protocol::read_json("-")?
    };
    config.validate()?;
    if args == ["--supervised-saved"] {
        let parent = stop.clone();
        std::thread::spawn(move || {
            use std::io::Read;
            let _ = std::io::stdin().read(&mut [0; 1]);
            parent.cancel();
        });
    }
    if args.first().is_some_and(|arg| arg == "check") {
        println!(
            "{}",
            message(
                "Host configuration valid; no sockets/services/settings changed",
                "Конфигурация Host корректна. Сокеты, службы и настройки не изменены."
            )
        );
        return Ok(());
    }
    if let Some(expiry) = config.expires_at {
        let deadline = stop.clone();
        let now = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)?
            .as_secs();
        tokio::spawn(async move {
            tokio::time::sleep(std::time::Duration::from_secs(expiry.saturating_sub(now))).await;
            deadline.cancel();
        });
    }
    let signal = stop.clone();
    tokio::spawn(async move {
        let _ = tokio::signal::ctrl_c().await;
        signal.cancel();
    });
    let _monitor = if let Some(settings) = &config.linux_monitor {
        Some(zvyaz_mac_agent::linux_monitor::Runtime::start(
            settings.history,
        )?)
    } else {
        None
    };
    let mut tasks = tokio::task::JoinSet::new();
    if let Some(relay) = config.relay {
        tasks.spawn(zvyaz_mac_agent::run(relay, config.ssh, stop.clone()));
    }
    if let Some(lan) = config.lan {
        let listener = tokio::net::TcpListener::bind(lan).await?;
        if supervised {
            use std::io::Write;
            std::io::stdout().write_all(b"{\"version\":1,\"type\":\"lan_ready\"}\n")?;
        }
        tasks.spawn(zvyaz_mac_agent::lan::serve_bound(
            listener,
            config.ssh,
            stop.clone(),
        ));
    }
    tokio::select! {
        _=stop.cancelled()=>{},
        done=tasks.join_next()=>{stop.cancel();if let Some(done)=done {done??;}else{bail!("{}", message("Host transport stopped", "Транспорт Host остановлен."));}}
    }
    stop.cancel();
    tasks.abort_all();
    while tasks.join_next().await.is_some() {}
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn host_languages() {
        for locale in ["ru_RU.UTF-8", "ru", "ru-RU"] {
            assert!(russian(locale));
        }
        for locale in ["en", "C", "rust", "de_DE"] {
            assert!(!russian(locale));
        }
    }
    #[test]
    fn portable_host_refuses_remote_ssh_and_wildcard_lan() {
        let mut config = Config {
            linux_monitor: None,
            version: 1,
            expires_at: None,
            ssh: "127.0.0.1:22".parse().unwrap(),
            relay: None,
            lan: Some("192.168.1.2:19231".parse().unwrap()),
        };
        assert!(config.validate().is_ok());
        config.ssh = "8.8.8.8:22".parse().unwrap();
        assert!(config.validate().is_err());
        config.ssh = "127.0.0.1:22".parse().unwrap();
        config.lan = Some("0.0.0.0:19231".parse().unwrap());
        assert!(config.validate().is_err());
        config.lan = None;
        assert!(config.validate().is_err());
    }
}
