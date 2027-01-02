//! This device in a Wired network, against a real server that holds one
//! (`NUDGE_FAUX_WIRED=1 packages/server/scripts/faux-server.ts`). Skipped, saying so, without
//! `node`, the built packages (`pnpm build`) or Wired's Node binding (`pnpm wired:fetch`).
//!
//! One test: a process is one device, in one network.

use std::path::Path;
use std::process::Stdio;
use std::sync::Arc;
use std::time::Duration;

use nudge_client::protocol::*;
use nudge_client::*;
use serde_json::Value;
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::process::Command;
use tokio::time::timeout;

/// Kept for documentation (RFC 5737): nothing answers there, so what gets through went over Wired.
const HOME: &str = "http://192.0.2.1:8787";

#[tokio::test]
async fn reaches_home_over_wired_at_an_address_that_goes_nowhere() {
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../..");
    if !root.join("packages/server/dist/index.js").exists() {
        eprintln!("skipped: no packages/server/dist; run `pnpm build` first");
        return;
    }
    let spawned = Command::new("node")
        .arg(root.join("packages/server/scripts/faux-server.ts"))
        .env("NUDGE_FAUX_WIRED", "1")
        .current_dir(&root)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .kill_on_drop(true)
        .spawn();
    let Ok(mut process) = spawned else {
        eprintln!("skipped: no node");
        return;
    };
    let mut lines = BufReader::new(process.stdout.take().unwrap()).lines();
    let line = timeout(Duration::from_secs(60), lines.next_line()).await;
    let started = line.expect("the server starts").unwrap().unwrap();
    let started: Value = serde_json::from_str(&started).unwrap();
    if started["wired"].is_null() {
        eprintln!("skipped: no Wired; run `pnpm wired:fetch` first");
        return;
    }
    let invited: WiredDeviceResponse = serde_json::from_value(started["wired"].clone()).unwrap();
    let ann = started["tokens"]["ann"].as_str().unwrap();
    let tokens = || Arc::new(MemoryTokens::new(Some(ann.to_owned()))) as Arc<dyn TokenStore>;

    let dir = std::env::temp_dir().join(format!("nudge-wired-{}", new_request_id()));
    set_wired_directory(&dir);
    assert_eq!(wired_device(), None);

    // A join that fails leaves nothing behind, and the invite still works.
    let wrong = WiredDeviceResponse {
        invite: "wired1nonsense".into(),
        ..invited.clone()
    };
    assert!(join_wired_network(HOME, wrong).await.is_err());
    assert_eq!(wired_device(), None);

    let device = join_wired_network(HOME, invited.clone()).await.unwrap();
    assert_eq!(
        device,
        WiredDevice {
            server: HOME.into(),
            name: invited.name.clone(),
            node: "box".into(),
        }
    );
    assert!(join_wired_network(HOME, invited).await.is_err());

    // Requests: without a token, with one, with a body, and one the server refuses.
    assert_eq!(list_assistants(HOME).await.unwrap().assistants.len(), 2);
    let api = Api::new(HOME, "robin", tokens()).unwrap();
    assert_eq!(api.me().await.unwrap().player.display_name, "Ann");
    assert_eq!(
        api.delete_room("lobby").await.unwrap_err().status(),
        Some(403)
    );
    assert!(wired_path().await.is_some());
    // More than one stream's worth, both ways.
    let bytes: Vec<u8> = (0..3_000_000u32).map(|n| (n % 251) as u8).collect();
    let kept = api
        .upload_attachment("trip", "big.bin", "application/octet-stream", bytes.clone())
        .await
        .unwrap();
    assert_eq!(api.attachment("trip", &kept.id).await.unwrap(), bytes);

    // By its name in the network too.
    let named = Api::new("http://nudge.box.wired", "robin", tokens()).unwrap();
    assert_eq!(named.me().await.unwrap().player.display_name, "Ann");

    // The live socket, which opens again by itself once the node was started anew.
    let description = ClientDescription {
        name: "test".into(),
        version: "1".into(),
        platform: "rust".into(),
    };
    let client = NudgeClient::new(ClientConfig::new(HOME, "robin", description), tokens()).unwrap();
    let mut status = client.connection().statuses();
    client.open();
    for round in 0..2 {
        let open = status.wait_for(|status| matches!(status, ConnectionStatus::Open { .. }));
        let open = timeout(Duration::from_secs(40), open).await;
        drop(
            open.unwrap_or_else(|_| panic!("opened in round {round}"))
                .unwrap(),
        );
        if round == 0 {
            refresh_wired().await;
            let lost = status.wait_for(|status| !matches!(status, ConnectionStatus::Open { .. }));
            drop(
                timeout(Duration::from_secs(40), lost)
                    .await
                    .unwrap()
                    .unwrap(),
            );
        }
    }
    client.close();

    // The app restarts: the place in the network is kept, and needs no invite.
    refresh_wired().await;
    set_wired_directory(&dir);
    assert_eq!(wired_device(), Some(device.clone()));
    assert_eq!(api.me().await.unwrap().player.display_name, "Ann");

    // Home takes the device out: it says so, rather than going around Wired.
    let stdin = process.stdin.as_mut().unwrap();
    let line = format!("remove {}\n", device.name);
    stdin.write_all(line.as_bytes()).await.unwrap();
    tokio::time::sleep(Duration::from_secs(1)).await;
    refresh_wired().await;
    let refused = api.me().await.unwrap_err().to_string();
    assert!(refused.contains("isn't let into"), "{refused}");

    leave_wired_network().await.unwrap();
    assert_eq!(wired_device(), None);
    set_wired_directory(&dir);
    assert_eq!(wired_device(), None);
    let _ = std::fs::remove_dir_all(dir);
}
