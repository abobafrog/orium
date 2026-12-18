<p align="center"><b>English</b> · <a href="README.md">Русский</a></p>

![ORIUM — Beyond distance](docs/assets/hero.svg)

<p align="center">
<a href="https://github.com/abobafrog/orium/actions/workflows/checks.yml"><img alt="Rust checks" src="https://github.com/abobafrog/orium/actions/workflows/checks.yml/badge.svg" /></a>
<a href="LICENSE"><img alt="Apache 2.0" src="https://img.shields.io/badge/license-Apache--2.0-8caee0" /></a>
<img alt="Developer alpha" src="https://img.shields.io/badge/status-developer%20alpha-e6b86a" />
<img alt="Rust 1.95" src="https://img.shields.io/badge/Rust-1.95-d6a074" />
<img alt="Swift" src="https://img.shields.io/badge/Swift-native%20UI-f08062" />
</p>

**Your computer, with you on your iPhone.** ORIUM brings a terminal, local web projects and monitoring tools into a native remote workspace. Direct LAN and a self-hosted relay carry the same end-to-end SSH stream with mandatory host-key pinning.

[Install](#installation) · [Features](#features) · [Architecture](#architecture) · [Measurements](#measurements) · [Build](#build-from-source) · [Roadmap](ROADMAP.md)

> **Developer alpha.** The basic SSH → tmux → localhost flow has been tested on a physical iPhone. New features have separate acceptance limits. Linux CI does not establish iOS or Windows runtime acceptance. See [TESTING](TESTING.md); detailed engineering documents currently use Russian.

## The idea

Your working environment stays on your computer: processes, tools and web servers keep running there. The iPhone becomes a native window into that environment, with a terminal, project browser and telemetry.

ORIUM has three parts: the **workspace** on the phone, the **Host** on your computer and **byte delivery** over direct LAN or a self-hosted relay. SSH authenticates endpoints; a relay address or discovered LAN host is not proof of the computer's identity.

## A workflow at a glance

| Task | Flow |
|---|---|
| Continue work | Attach to tmux and return to the running process |
| Open a dev server | Explicitly approve a loopback port and open it in WKWebView |
| Check the host | Read actual metrics, processes and recorded history |
| Investigate a problem | Inspect Git status, ports, Docker inventory or HTTP Doctor |
| Recover from a disconnect | Repeat SSH pin/auth and reattach tmux without replaying old input |

## Why ORIUM

- **Native workspace.** SwiftUI, SwiftTerm and WKWebView present each task directly.
- **One trust model.** LAN and relay change delivery while preserving SSH host-key and device-key authentication.
- **Tools beside your work.** Terminal, localhost projects, monitoring and read-only inspection in one app.
- **Your infrastructure.** Self-host the relay; installers work locally without contacting it.
- **Bounded resources.** Shared collection, bounded queues and explicit cancellation, with short measured samples below.

## Features

| Tool | Implemented | Validation and limits |
|---|---|---|
| Terminal | SwiftTerm, real PTY, up to four tabs, special keys and paste | Two tabs and tmux process reattachment tested on iPhone; four-renderer load acceptance pending |
| Connection | LAN discovery/direct transport, WSS relay fallback, SSH host pin, reconnect | Basic LAN/relay and LTE/Wi-Fi flows tested on iPhone with VPN enabled |
| Web projects | Explicit loopback-port forwarding, WKWebView, local project names | localhost tested on iPhone; HMR/CORS compatibility depends on the project |
| Monitoring | Shared Rust collector, CPU/RAM, processes, disks, network and OS-dependent metrics | Basic live metrics tested on iPhone; OS capabilities differ |
| History and alerts | SQLite schema 2, charts, export, local rules and events | Latest history/rules tested locally; full device acceptance pending |
| Processes and memory | Native inventory, top RAM review and confirmed termination; Happ and connection components are protected | Local checks; destructive actions require a separate UI confirmation |
| Git | Read-only status, history, branches and bounded reports through a helper | Basic reading tested on iPhone; complete diff matrix pending |
| Developer tools | Port inspector, HTTP Doctor, Pocket DevTools, Docker inventory, quick commands | Implemented with local checks; full device matrix pending |
| Mac screen | One-shot bounded JPEG preview with explicit macOS permission | Tested on iPhone; no video stream or pointer control |
| Widgets / Dynamic Island | WidgetKit, connection state and CPU Live Activity | Local build and Simulator; physical acceptance pending |
| APNs | Registration and provider with Keychain-held credentials | Prepared; delivery unverified. Paid Apple Developer Program required; disabled by default for Personal Team |
| Host | Native macOS UI, Linux CLI/collector/history, Windows CLI and optional GUI | Latest Linux/Windows installers still need end-user OS acceptance |

SFTP, native Windows snapshots and a persistent Mac trusted-device manager are implemented in source with separate acceptance limits. Full remote desktop remains on the [roadmap](ROADMAP.md).

## Installation

Download packages and exact terminal commands: **[ORIUM Releases](https://github.com/abobafrog/orium-releases)**.

| Platform | Package | Run after obtaining and extracting the package |
|---|---|---|
| macOS Apple Silicon | Complete offline ZIP | `bash ./install-macos.sh` |
| Linux x86_64 | tar.gz | `bash ./install.sh` |
| Windows x86_64 | ZIP | `.\orium-host.exe install` |
| iPhone / iPad | Source and Xcode | [iOS setup](docs/SETUP_IPHONE.md) |

Installation from a local package needs **no network, relay or SSH server**. Download from GitHub or transfer the same package locally. Installers do not launch the app or change SSH, firewall, VPN, login items or PATH. Remote access is configured separately.

The macOS public alpha uses an ad-hoc signature without notarization; Windows has no Authenticode signature. Do not disable system protection to install an alpha. iOS currently requires your own build; TestFlight/App Store distribution is not set up. [Offline installation details](docs/OFFLINE_INSTALL.md).

## Architecture

```mermaid
flowchart LR
    UI["iPhone · SwiftUI / SwiftTerm / WKWebView"] --> FFI["C ABI"]
    FFI --> Core["Rust Core · pinned SSH client"]
    Core --> Stream["AsyncRead + AsyncWrite"]
    Stream -->|LAN| Host["ORIUM Host"]
    Stream -->|WSS| Relay["Self-hosted relay · opaque bytes"]
    Relay -->|WSS| Host
    Host -->|numeric loopback| SSH["System OpenSSH"]
    SSH --> Tmux["PTY / tmux"]
    SSH -->|approved ports| Web["Local projects and tools"]
```

**SSH terminates on the iPhone and host computer.** The relay cannot decrypt SSH or read terminal input, screen data or web content. It sees network metadata and can interrupt traffic. Obtain the initial host pin through an independently trusted channel.

Swift owns UI, Keychain and lifecycle. Rust owns transport, SSH, bounded queues, cancellation and collection. The helper connects only to a configured numeric loopback SSH endpoint; forwarded services also require explicit numeric loopback-port approval.

```text
apps/ios/            SwiftUI, terminal, browser, widgets, Live Activity
apps/macos/          Host UI, Git/screen helpers, optional APNs provider
crates/core/         SSH sessions, PTY, tunnels, reconnect, pairing
crates/transport/    bounded WebSocket ↔ async byte stream
crates/protocol/     wire types, limits, private bootstrap files
crates/mac-agent/    Host lifecycle, LAN, Linux/Windows adapters
crates/monitor/      shared collector, history, rules, native OS adapters
crates/relay-server/ routing, hashed credentials, revoke, health/metrics
crates/ffi/         C interface for Swift
crates/cli/         interactive reference client
scripts/            build, local installers, verification
```

Host-side monitoring history is opt-in. The shared collector bounds subscribers and drops slow consumers. While device approval is valid, ORIUM keeps the session open on background entry. iOS can suspend execution or close the connection. A successful Face ID/passcode approval can be remembered in memory for 30 minutes for the same profile, including phone lock; Stop, profile changes and app restart revoke it. tmux preserves the process; a new connection repeats pinning and authentication and never replays buffered input.

[Architecture details](ARCHITECTURE.md) · [Threat model](SECURITY.md) · [Networking limits](docs/NETWORKING.md)

## Measurements

![Observed collector peak RSS](docs/assets/collector-rss.svg)

Actual local regression: **four separate 60-second phases** on macOS Apple Silicon, using the release collector after the atomic-history fix. Each phase starts a new process. RSS peaks are sampled with `ps`, not a continuous profiler. This is **collector-only** memory, excluding SwiftUI, SSH and terminal renderers. Observed EOF shutdown was 2–8 ms. These samples are not a RAM bound or latency guarantee.

![Download package sizes](docs/assets/packages.svg)

Separate downloads; MB = 1,000,000 bytes. macOS includes the offline installer and DMG; Linux/Windows include their host packages. These are different payloads, not an OS efficiency comparison. Runtime features remain intact; byte-identical license texts are deduplicated.

[Method and limitations](PERFORMANCE.md) · [Raw public data](docs/benchmarks/2026-12-07.json) · [Build storage](docs/BUILD_STORAGE.md)

## Build from source

Requirements: Git, **Rust 1.95.0** and platform build tools. Native UI builds require macOS, Swift 6 / full Xcode and the relevant SDKs. Linux CI uses Ubuntu 24.04; Linux release binaries use Ubuntu 22.04. Oldest declared OS versions have not all been validated.

```sh
git clone https://github.com/abobafrog/orium.git
cd orium
rustup toolchain install 1.95.0 --profile minimal --component rustfmt --component clippy
rustup override set 1.95.0
cargo +1.95.0 build --workspace --locked
```

Build macOS Host with home-path remapping and an ad-hoc signature:

```sh
ORIUM_PUBLIC_BUILD=1 bash scripts/build-macos.sh
```

iOS: [prepare Rust targets and FFI](docs/SETUP_IPHONE.md), then:

```sh
python3 scripts/generate-xcode-project.py --clean-signing
bash scripts/build-ios-app.sh simulator
```

Select your own signing team in Xcode for a physical iPhone. Never commit signing settings, provisioning profiles, keys or access profiles. APNs/App Groups require explicit configuration for an eligible paid team. Setup: [Mac](docs/SETUP_MAC.md) · [iPhone](docs/SETUP_IPHONE.md) · [self-hosted relay](docs/SETUP_RELAY.md).

## Contributing

Read [CONTRIBUTING](CONTRIBUTING.md), [ROADMAP](ROADMAP.md) and [known limitations](docs/KNOWN_LIMITATIONS.md). Bug reports should include platform and reproduction steps after removing addresses, keys, profiles and personal data.

```sh
cargo fmt --all -- --check
cargo clippy --workspace --all-targets --locked -- -D warnings
cargo test --workspace --locked
python3 scripts/check-public-tree.py
```

Tests require loopback bind. External endpoints and OS services require owner-managed configuration. Keep VPN enabled.

**License:** [Apache-2.0](LICENSE). Dependency licenses ship with releases. Some internal module, bundle and wire identifiers retain the name Zvyaz for compatibility.

## SFTP file browser (current source)

iOS Tools → Files now provides directory browsing, streaming uploads/downloads, progress and cancellation over a channel of the existing pinned SSH session. Existing targets are never overwritten; transfers are not replayed after reconnect. Initial bounds: one file up to 1 GiB, 16 KiB chunks, 128 directory entries. The SSH server must explicitly support the SFTP subsystem; existing services are not changed automatically. Local stock OpenSSH and pinned SSH fixtures pass; physical iPhone acceptance remains pending. See [SFTP boundaries](docs/SFTP.md) and [validation status](TESTING.md). Published alpha.3 packages do not gain this feature automatically.

Windows native snapshot monitoring and the Mac trusted-device manager are implemented in source; see [scope and acceptance limits](docs/WINDOWS_MONITOR_AND_TRUST.md). The published alpha has not been updated.
