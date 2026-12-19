**English** · [Русский](./README.ru.md)

<h1 align="center">
  <img src="./assets/brand/ORIUM-master.png" width="100" alt=""><br>
  ORIUM
</h1>
<p align="center"><strong>Your Mac, anywhere.</strong></p>
<p align="center">
  <img alt="Developer alpha" src="https://img.shields.io/badge/status-developer_alpha-995B19">
  <img alt="iOS 17+" src="https://img.shields.io/badge/iOS-17%2B-345784">
  <a href="./LICENSE"><img alt="Apache 2.0" src="https://img.shields.io/badge/license-Apache_2.0-405B58"></a>
</p>

ORIUM is a native, open-source iPhone app for working on your Mac remotely. Pick up a terminal session, transfer files over SFTP, check memory use or preview a local web app without exposing its port to the internet.

**[Get started](#get-started)** · [Architecture](#architecture) · [Self-hosting](#self-hosting) · [Limitations](#limitations)

## Screenshots

**English** · [View the Russian interface](./README.ru.md#интерфейс)

<p align="center">
  <a href="./docs/assets/screenshots/en/home.png"><img width="31%" src="./docs/assets/screenshots/en/home.png" alt="Connect a computer"></a>
  <a href="./docs/assets/screenshots/en/terminal.png"><img width="31%" src="./docs/assets/screenshots/en/terminal.png" alt="Terminal settings"></a>
  <a href="./docs/assets/screenshots/en/files.png"><img width="31%" src="./docs/assets/screenshots/en/files.png" alt="SFTP file browser"></a>
</p>

<p align="center">Connect a computer · Terminal settings · SFTP file browser</p>

<p align="center">
  <a href="./docs/assets/screenshots/en/projects.png"><img width="31%" src="./docs/assets/screenshots/en/projects.png" alt="Local projects"></a>
  <a href="./docs/assets/screenshots/en/tools.png"><img width="31%" src="./docs/assets/screenshots/en/tools.png" alt="Tools"></a>
  <a href="./docs/assets/screenshots/en/settings.png"><img width="31%" src="./docs/assets/screenshots/en/settings.png" alt="Language and appearance"></a>
</p>

<p align="center">Local projects · Tools · Language and appearance</p>

<details>
<summary>ORIUM Host on macOS</summary>

![ORIUM Host](./docs/assets/screenshots/en/host.png)

</details>

*Captured in iOS Simulator and an isolated macOS Host window.*

### Language

On iPhone and macOS, open **Settings → Language** and choose **System**, **English** or **Русский**. ORIUM remembers your choice. System uses English when the device language is unsupported.

The Windows Host window and Linux CLI messages follow the system language. Set `ORIUM_LANGUAGE=en` or `ORIUM_LANGUAGE=ru` before launch to override it. Some technical diagnostics remain in English.

## Features

- **[Terminal](./docs/TERMINAL_SESSIONS.md)** — run a shell in SwiftTerm, switch between tabs and reattach to a running tmux session after a disconnect.
- **[Files](./docs/SFTP.md)** — browse folders, upload from iPhone and save downloads to Files. Send text in either direction with an explicit clipboard action.
- **Local projects** — open an approved loopback port in WKWebView and inspect a page with [Pocket DevTools](./docs/POCKET_DEVTOOLS.md).
- **Monitoring** — check CPU, memory, history and [processes](./docs/PROCESSES.md). Inspect [Git](./docs/GIT_CENTER.md), [ports](./docs/PORT_INSPECTOR.md) and [Docker](./docs/REMOTE_DOCKER.md) without leaving the app.
- **Mac preview** — request a single screenshot with macOS permission. There is no live desktop or mouse control.

## Architecture

Your shell, files and web servers stay on the Mac. SwiftUI handles the interface and app lifecycle. The Rust core opens an SSH session over either route and checks the pinned host key on every connection.

```mermaid
flowchart TD
    Phone["iPhone · SwiftUI + Rust SSH"] <-->|LAN| Host["ORIUM Host · macOS"]
    Phone <-->|WSS| Relay["Self-hosted relay"]
    Relay <-->|WSS| Host
    Host <-->|loopback| SSH["OpenSSH"]
    SSH --> Shell["PTY / tmux"]
    SSH --> Files["SFTP"]
    SSH --> Web["localhost"]
```

The Host forwards bytes to a configured loopback SSH endpoint. SSH ends at OpenSSH on your Mac. The relay can see connection metadata and interrupt traffic, but it does not hold the SSH session keys. [Architecture notes](./ARCHITECTURE.md) · [Transport](./docs/NETWORKING.md)

## Get started

> **Developer alpha.** Start on a trusted LAN with a Mac you control. No external server is required for this setup. This branch is built from source. Most linked guides are in Russian.

Use an Apple Silicon Mac with macOS 13 or later, Git, rustup, full Xcode with Swift 6, the iOS SDK, Simulator and Metal Toolchain. You need an iPhone running iOS 17 or later for a device install. These are deployment targets, not a list of tested OS versions.

### 1. Build the Mac and iPhone apps

```sh
git clone https://github.com/abobafrog/orium.git
cd orium
rustup toolchain install 1.95.0 --profile minimal
rustup override set 1.95.0
rustup target add aarch64-apple-ios aarch64-apple-ios-sim
ORIUM_PUBLIC_BUILD=1 bash scripts/build-macos.sh
bash scripts/build-ios.sh
open apps/ios/*.xcodeproj
```

Run these commands in a fresh checkout. The iOS script builds the Rust XCFramework and refuses to overwrite an existing one. The Mac build uses ad hoc signing. Copy `build/ORIUM Host.app` to Applications and open it. Building the app does not enable SSH. [Mac setup](./docs/SETUP_MAC.md) · [Offline packages](./docs/OFFLINE_INSTALL.md)

### 2. Install on iPhone

In Xcode, resolve SwiftTerm, select your Apple team for the app and ORIUMActivity, and set unique bundle IDs with the extension ID prefixed by the app ID. Select your iPhone and run the iOS app scheme. Personal Team builds expire and need re-signing. Keep the same team and identifiers for updates. There is no App Store or TestFlight install for this branch. [Signing and build guide](./docs/SETUP_IPHONE.md)

### 3. Connect to your Mac

1. Follow [Mac setup](./docs/SETUP_MAC.md) to prepare a dedicated OpenSSH endpoint on numeric loopback. Install tmux and enable the SFTP subsystem if you want file transfers.
2. In Host, select the Mac’s LAN address and click **Включить LAN** (enable LAN). On iPhone, choose **Другие способы** (other methods) for manual setup. Create a device key, authorize only its public half on the Mac and verify the host fingerprint directly on the Mac. If you have configured the [QR issuer](./docs/QR_ENROLLMENT.md), you can use its invitation instead.
3. Select the computer, connect and open the terminal. Try `pwd`. To preview a local web project, approve its specific loopback port first. [First connection](./docs/FIRST_CONNECTION.md)

## Self-hosting

When your phone cannot reach the Mac directly, run [ORIUM Relay](./crates/relay-server) on a server you control. Configure TLS, issue separate credentials for the phone and Host, and start the Host helper. Both ends connect out over WSS. The example domain in the [deployment guide](./docs/SETUP_RELAY.md) is a placeholder.

## Security and privacy

The iPhone keeps credentials in Keychain. Discovery alone does not establish trust. The shell and SFTP inherit the SSH account’s permissions. The home directory is a starting point, not a sandbox. Revoke access on the host when a device is lost. Deleting its local profile is insufficient.

ORIUM has not had an independent security audit. Keep keys, QR invitations, profiles and terminal output out of public issues. [Threat model and private reporting](./SECURITY.md)

## Limitations

- **iPhone and Mac** are the primary targets. The basic SSH and tmux workflow has been tested on hardware. Locking the phone or switching networks can interrupt SSH. tmux keeps the process alive. ORIUM does not replay old input.
- **[SFTP](./docs/SFTP.md)** needs a tmux workspace and one free channel out of four shared by terminal sessions, monitoring and files. Transfers stop in the background. A dropped connection can leave a hidden `.part` file. The per-file limit is 1 GiB.
- **Experimental** — [Linux and Windows hosts](./docs/PORTABLE_HOST.md) have different capabilities. [Windows snapshots and trusted devices](./docs/WINDOWS_MONITOR_AND_TRUST.md), widgets, Live Activities and push delivery still need broader device testing. APNs requires an eligible paid team.

## Roadmap and contributing

Priorities include reconnecting after sleep, file transfers on unreliable networks and reproducible installs. See the [roadmap](./ROADMAP.md), [known limitations](./docs/KNOWN_LIMITATIONS.md), [test matrix](./TESTING.md) and [performance measurements](./PERFORMANCE.md).

Read the [contribution guide](./CONTRIBUTING.md) before opening a pull request. For a bug report, include the OS version, connection type, steps to reproduce and what you observed. Specify whether you used a simulator or physical hardware.

## License

[Apache License 2.0](./LICENSE)
