//! Real SSH registration through a local opaque relay; fixtures never enter app builds.
use anyhow::Result;
use russh::keys::{Algorithm, HashAlg, PrivateKey, PublicKey};
use std::{
    sync::Arc,
    time::{Duration, SystemTime, UNIX_EPOCH},
};
use tokio::sync::watch;
use tokio_util::sync::CancellationToken;
use zvyaz_core::{
    enrollment::{Invitation, OwnerDecision},
    generate_identity,
    pairing::{Bootstrap, receive, serve},
};
use zvyaz_protocol::RelayCredentials;
use zvyaz_relay::{AppState, Store};

#[tokio::test]
async fn new_identity_receives_keyless_profile_only_after_mac_approval_over_relay() -> Result<()> {
    pairing_roundtrip(Duration::ZERO, false).await
}

#[tokio::test]
async fn owner_confirmation_after_heartbeat_idle_window_still_delivers() -> Result<()> {
    pairing_roundtrip(Duration::from_secs(40), false).await
}

#[tokio::test]
async fn unmatched_relay_role_close_retries_with_same_invitation() -> Result<()> {
    pairing_roundtrip(Duration::ZERO, true).await
}

async fn pairing_roundtrip(owner_delay: Duration, close_first: bool) -> Result<()> {
    tokio::time::timeout(Duration::from_secs(70), async {
        let store = Arc::new(Store::open(":memory:")?);
        let temporary = store.provision_for(Duration::from_secs(60))?;
        let permanent = store.provision()?;
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await?;
        let url = format!("ws://{}", listener.local_addr()?);
        let intercepted = Arc::new(std::sync::atomic::AtomicBool::new(false));
        let once = intercepted.clone();
        let router =
            zvyaz_relay::router(AppState::new(store.clone())).layer(axum::middleware::from_fn(
                move |request: axum::extract::Request, next: axum::middleware::Next| {
                    let once = once.clone();
                    async move {
                        use axum::{extract::FromRequestParts, response::IntoResponse};
                        if close_first
                            && request.uri().path().ends_with("/mac")
                            && !once.swap(true, std::sync::atomic::Ordering::SeqCst)
                        {
                            let (mut parts, _) = request.into_parts();
                            let upgrade = axum::extract::WebSocketUpgrade::from_request_parts(
                                &mut parts,
                                &(),
                            )
                            .await
                            .unwrap();
                            return upgrade
                                .on_upgrade(|mut socket| async move {
                                    let _ =
                                        socket.send(axum::extract::ws::Message::Close(None)).await;
                                })
                                .into_response();
                        }
                        next.run(request).await
                    }
                },
            ));
        let relay = tokio::spawn(axum::serve(listener, router).into_future());
        let host = PrivateKey::random(&mut russh::keys::key::safe_rng(), Algorithm::Ed25519)?;
        let identity = generate_identity()?;
        let fingerprint = PublicKey::from_openssh(&identity.public_key)?
            .fingerprint(HashAlg::Sha256)
            .to_string();
        let invitation = Invitation {
            version: 1,
            nonce: zvyaz_protocol::random_secret(),
            relay: RelayCredentials {
                relay_url: url.clone(),
                route: temporary.route.clone(),
                token: temporary.phone_token.clone(),
            },
            host_fingerprint: host.fingerprint(HashAlg::Sha256).to_string(),
            expires_at: SystemTime::now().duration_since(UNIX_EPOCH)?.as_secs() + 60,
        };
        let bootstrap = Bootstrap {
            host_platform: None,
            native_linux_monitor: None,
            version: 1,
            relay: RelayCredentials {
                relay_url: url.clone(),
                route: permanent.route.clone(),
                token: permanent.phone_token.clone(),
            },
            username: "tester".into(),
            host_fingerprint: host.fingerprint(HashAlg::Sha256).to_string(),
            allowed_ports: vec![8000],
            tmux_session: Some("zvyaz".into()),
        };
        let mac = RelayCredentials {
            relay_url: url,
            route: temporary.route.clone(),
            token: temporary.mac_token.clone(),
        };
        let (candidate, mut candidates) = watch::channel(None);
        let (public_key, _) = watch::channel(None);
        let (owner, decision) = watch::channel(OwnerDecision::Waiting);
        let stop = CancellationToken::new();
        let server = tokio::spawn(serve(
            mac,
            invitation.clone(),
            host,
            bootstrap,
            zvyaz_core::pairing::Progress {
                candidate,
                public_key,
            },
            decision,
            stop.clone(),
        ));
        let phone = tokio::spawn(async move {
            receive(invitation, &identity.private_key, CancellationToken::new()).await
        });
        candidates.changed().await?;
        assert_eq!(*candidates.borrow(), Some(fingerprint.clone()));
        assert!(
            !phone.is_finished(),
            "profile arrived before owner approval"
        );
        tokio::time::sleep(owner_delay).await;
        assert!(!phone.is_finished(), "owner waiting lost the phone session");
        owner.send(OwnerDecision::Approve(fingerprint))?;
        let result = phone.await??;
        assert_eq!(result.relay.route, permanent.route);
        assert_eq!(result.allowed_ports, vec![8000]);
        let value = serde_json::to_value(&result)?;
        assert!(value.get("private_key").is_none());
        server.await??;
        assert_eq!(
            intercepted.load(std::sync::atomic::Ordering::SeqCst),
            close_first
        );
        store.revoke(&temporary.route)?;
        assert!(!store.authorize(
            &temporary.route,
            zvyaz_protocol::Role::Phone,
            &temporary.phone_token
        )?);
        stop.cancel();
        relay.abort();
        anyhow::Ok(())
    })
    .await??;
    Ok(())
}
