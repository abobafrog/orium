use std::{process::Command, sync::Arc};

#[test]
fn healthcheck_refuses_non_loopback_target() {
    let result = Command::new(env!("CARGO_BIN_EXE_zvyaz-relay"))
        .args(["healthcheck", "192.0.2.1:9230"])
        .output()
        .unwrap();
    assert!(!result.status.success());
    assert!(String::from_utf8_lossy(&result.stderr).contains("loopback"));
}

#[tokio::test]
async fn healthcheck_contacts_the_real_relay() -> anyhow::Result<()> {
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await?;
    let address = listener.local_addr()?.to_string();
    let app = zvyaz_relay::router(zvyaz_relay::AppState::new(Arc::new(
        zvyaz_relay::Store::open(":memory:")?,
    )));
    let server = tokio::spawn(async move {
        let _ = axum::serve(listener, app).await;
    });
    let status = tokio::task::spawn_blocking(move || {
        Command::new(env!("CARGO_BIN_EXE_zvyaz-relay"))
            .args(["healthcheck", &address])
            .output()
    })
    .await??;
    assert!(status.status.success());
    server.abort();
    Ok(())
}

#[tokio::test]
async fn healthcheck_rejects_an_unhealthy_http_response() -> anyhow::Result<()> {
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await?;
    let address = listener.local_addr()?.to_string();
    let app = axum::Router::new().route(
        "/healthz",
        axum::routing::get(|| async { axum::http::StatusCode::SERVICE_UNAVAILABLE }),
    );
    let server = tokio::spawn(async move {
        let _ = axum::serve(listener, app).await;
    });
    let status = tokio::task::spawn_blocking(move || {
        Command::new(env!("CARGO_BIN_EXE_zvyaz-relay"))
            .args(["healthcheck", &address])
            .output()
    })
    .await??;
    assert!(!status.status.success());
    server.abort();
    Ok(())
}
