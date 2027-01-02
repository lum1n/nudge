//! This device in its person's Wired network (github.com/lum1n/wired), so the app reaches a home
//! server with no open port and no VPN, wherever it is. The device joins once, with an invite from
//! `ServerApi::invite_wired_device`, and from then on everything sent to that server's address
//! (`http://192.168.1.20:8787`) goes to it over Wired instead: the address stays the server's name
//! in the app, and nothing else here or there changes. Nothing listens on the device.
//!
//! A device is in one network at most: the one its home holds.

use std::fs;
use std::io;
use std::path::{Path, PathBuf};
use std::pin::Pin;
use std::sync::{Arc, LazyLock, Mutex as StdMutex};
use std::task::{Context, Poll};
use std::time::{Duration, Instant};

use nudge_protocol::WiredDeviceResponse;
use serde::{Deserialize, Serialize};
use tokio::io::{AsyncRead, AsyncWrite, ReadBuf};
use tokio::sync::Mutex;
use url::Url;
use wired::{ErrorCode, Node, PathKind, RemoteError};

use crate::api::{ApiError, parse_server};

/// How long the device keeps trying to join: the app is open, and someone is waiting.
const JOIN_FOR: Duration = Duration::from_secs(45);
/// How long opening a stream may take before the node is taken for stale.
const DIAL_FOR: Duration = Duration::from_secs(12);
/// How long the node stays once nothing is open through it: it talks to its relay all the while,
/// which costs a phone battery. The next request starts it again.
const IDLE_FOR: Duration = Duration::from_secs(60);
/// A node is started again at most this often, so a home that is down isn't dialled harder.
const RESTART_EVERY: Duration = Duration::from_secs(20);

/// This device's place in a Wired network.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct WiredDevice {
    /// The server it reaches over Wired, by the address the app knows it by.
    pub server: String,
    /// The device's name in the network, such as `ann-s-iphone-3f2a1c`.
    pub name: String,
    /// The server's name in the network, such as `box`.
    pub node: String,
}

/// How traffic to the server goes, once it does.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum WiredPath {
    Direct,
    /// Through a relay, which sees only ciphertext.
    Relay,
}

#[derive(Clone)]
struct Running {
    node: Node,
    since: Instant,
    /// Held by every stream through the node, so its count says how many are open.
    open: Arc<()>,
}

impl Running {
    fn new(node: Node) -> Self {
        let running = Running {
            node,
            since: Instant::now(),
            open: Arc::new(()),
        };
        tokio::spawn(close_when_idle(running.since));
        running
    }
}

/// Closes the node started at `since` once nothing has been open through it for a while.
async fn close_when_idle(since: Instant) {
    let mut idle = false;
    loop {
        tokio::time::sleep(IDLE_FOR / 2).await;
        let mut running = NODE.lock().await;
        let Some(current) = running.as_ref().filter(|r| r.since == since) else {
            return;
        };
        if Arc::strong_count(&current.open) > 1 {
            idle = false;
        } else if !idle {
            idle = true;
        } else if let Some(current) = running.take() {
            current.node.close().await;
            return;
        }
    }
}

/// A stream to a server, open until dropped.
pub(crate) struct Stream {
    stream: wired::Stream,
    _open: Arc<()>,
}

impl AsyncRead for Stream {
    fn poll_read(
        mut self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &mut ReadBuf<'_>,
    ) -> Poll<io::Result<()>> {
        Pin::new(&mut self.stream).poll_read(cx, buf)
    }
}

impl AsyncWrite for Stream {
    fn poll_write(
        mut self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &[u8],
    ) -> Poll<io::Result<usize>> {
        Pin::new(&mut self.stream).poll_write(cx, buf)
    }

    fn poll_flush(mut self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        Pin::new(&mut self.stream).poll_flush(cx)
    }

    fn poll_shutdown(mut self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        Pin::new(&mut self.stream).poll_shutdown(cx)
    }
}

#[derive(Default)]
struct State {
    dir: Option<PathBuf>,
    device: Option<WiredDevice>,
}

/// The process's one place in a network: requests are made from many clients, and they share it.
static STATE: LazyLock<StdMutex<State>> = LazyLock::new(StdMutex::default);
/// The node, started on first use. Held while it starts, so callers wait for the one start.
static NODE: LazyLock<Mutex<Option<Running>>> = LazyLock::new(Mutex::default);

fn device_file(dir: &Path) -> PathBuf {
    dir.join("device.json")
}

fn node_dir(dir: &Path) -> PathBuf {
    dir.join("node")
}

/// Where the device keeps its key and its place in the network: a directory only the app reads,
/// left out of backups, since a copy of the key is a second device with the same name. Call once,
/// before anything is sent; without it the device can't join a network.
pub fn set_wired_directory(dir: impl Into<PathBuf>) {
    let dir = dir.into();
    let device = fs::read(device_file(&dir))
        .ok()
        .and_then(|bytes| serde_json::from_slice(&bytes).ok());
    *STATE.lock().unwrap() = State {
        dir: Some(dir),
        device,
    };
}

/// This device's place in a Wired network, if it joined one.
pub fn wired_device() -> Option<WiredDevice> {
    STATE.lock().unwrap().device.clone()
}

/// How traffic to the server goes now; `None` while there is no connection to it.
pub async fn wired_path() -> Option<WiredPath> {
    let device = wired_device()?;
    let running = NODE.lock().await;
    Some(match running.as_ref()?.node.path(&device.node)? {
        PathKind::Direct => WiredPath::Direct,
        PathKind::Relay => WiredPath::Relay,
    })
}

/// Joins the network with what `server` answered, checks the server is reached through it, and
/// from then on sends what is for `server` over it. When any of that fails, nothing has changed.
pub async fn join_wired_network(
    server: &str,
    invited: WiredDeviceResponse,
) -> Result<WiredDevice, ApiError> {
    let url = parse_server(server)?;
    let dir = STATE.lock().unwrap().dir.clone().ok_or_else(|| {
        ApiError::Network("This app keeps no place for Wired (set_wired_directory)".into())
    })?;
    let mut running = NODE.lock().await;
    if wired_device().is_some() {
        return Err(ApiError::Network(
            "This device is in a Wired network already: leave it first".into(),
        ));
    }
    let invite = invited
        .invite
        .parse()
        .map_err(|error| ApiError::Decode(format!("{error:#}")))?;
    // Whatever a join that failed left behind.
    forget(&dir)?;
    let device = WiredDevice {
        server: url.origin().ascii_serialization(),
        name: invited.name,
        node: invited.server,
    };
    let joined = async {
        private_dir(&node_dir(&dir)).map_err(unsaved)?;
        let node = Node::builder(&device.name)
            .state_dir(node_dir(&dir))
            .invite(invite)
            .join_timeout(JOIN_FOR)
            .spawn()
            .await
            .map_err(|error| explain(&error))?;
        // In the network, but is the server? It lists itself as the one that holds it.
        let reached = dial(&node, &device.node).await.map(drop);
        let saved = reached.and_then(|()| {
            let bytes = serde_json::to_vec(&device).expect("a device serializes");
            fs::write(device_file(&dir), bytes).map_err(unsaved)
        });
        match saved {
            Ok(()) => Ok(node),
            Err(error) => {
                node.close().await;
                Err(error)
            }
        }
    }
    .await;
    match joined {
        Ok(node) => {
            *running = Some(Running::new(node));
            STATE.lock().unwrap().device = Some(device.clone());
            Ok(device)
        }
        Err(error) => {
            let _ = forget(&dir);
            Err(error)
        }
    }
}

/// Leaves the network here: the server is reached at its own address again. The server still
/// lists the device until its owner removes it (`ServerApi::remove_wired_member`).
pub async fn leave_wired_network() -> Result<(), ApiError> {
    let mut running = NODE.lock().await;
    let dir = {
        let mut state = STATE.lock().unwrap();
        state.device = None;
        state.dir.clone()
    };
    if let Some(running) = running.take() {
        running.node.close().await;
    }
    dir.map_or(Ok(()), |dir| forget(&dir))
}

/// Takes the node for stale, as after the device slept or changed networks: the next request
/// starts it again. Harmless when it isn't.
pub async fn refresh_wired() {
    if let Some(running) = NODE.lock().await.take() {
        running.node.close().await;
    }
}

/// The node `url` is reached at over Wired: the server this device joined, by its own address, or
/// any server in the network by its Wired one, `http://nudge.<name>.wired`.
pub(crate) fn wired_target(url: &Url) -> Option<String> {
    let device = wired_device()?;
    target(&device, url)
}

fn target(device: &WiredDevice, url: &Url) -> Option<String> {
    let mut http = url.clone();
    // A socket's address is its server's, but for the scheme.
    let _ = http.set_scheme(match url.scheme() {
        "ws" => "http",
        "wss" => "https",
        other => other,
    });
    if http.origin().ascii_serialization() == device.server {
        return Some(device.node.clone());
    }
    let name = url.host_str()?.strip_suffix(".wired")?;
    name.strip_prefix("nudge.")
        .filter(|node| wired::valid_name(node))
        .map(str::to_owned)
}

/// A stream to the API of the server called `name`.
pub(crate) async fn open(name: &str) -> Result<Stream, ApiError> {
    let started = node(None).await?;
    let stream = match dial(&started.node, name).await {
        // A phone that slept or changed networks can leave the node on sockets and connections
        // that go nowhere, which it takes long to notice: try once more on a fresh one.
        Err(_) if started.since.elapsed() > RESTART_EVERY => {
            let fresh = node(Some(started.since)).await?;
            let stream = dial(&fresh.node, name).await?;
            return Ok(Stream {
                stream,
                _open: fresh.open,
            });
        }
        dialled => dialled?,
    };
    Ok(Stream {
        stream,
        _open: started.open,
    })
}

/// The running node, starting it when there is none, or when the one that runs is the one
/// started at `stale`.
async fn node(stale: Option<Instant>) -> Result<Running, ApiError> {
    let mut running = NODE.lock().await;
    if let Some(current) = running.as_ref()
        && stale != Some(current.since)
    {
        return Ok(current.clone());
    }
    if let Some(old) = running.take() {
        old.node.close().await;
    }
    let (dir, device) = {
        let state = STATE.lock().unwrap();
        (state.dir.clone(), state.device.clone())
    };
    let (Some(dir), Some(device)) = (dir, device) else {
        return Err(ApiError::Network(
            "This device isn't in a Wired network".into(),
        ));
    };
    let node = Node::builder(&device.name)
        .state_dir(node_dir(&dir))
        .join_timeout(DIAL_FOR)
        .spawn()
        .await
        .map_err(|error| explain(&error))?;
    let started = Running::new(node);
    *running = Some(started.clone());
    Ok(started)
}

async fn dial(node: &Node, name: &str) -> Result<wired::Stream, ApiError> {
    match tokio::time::timeout(DIAL_FOR, node.dial(&format!("nudge@{name}"))).await {
        Ok(Ok(stream)) => Ok(stream),
        Ok(Err(error)) => Err(explain(&error)),
        Err(_) => Err(ApiError::Network(format!(
            "{name} didn't answer over Wired"
        ))),
    }
}

/// What went wrong, for the person: that the device was removed is theirs to act on.
fn explain(error: &anyhow::Error) -> ApiError {
    match error.downcast_ref::<RemoteError>().map(|e| e.code) {
        Some(ErrorCode::Denied | ErrorCode::Unauthorized | ErrorCode::WrongNetwork) => ApiError::Network(
            "This device isn't let into the server's Wired network. Disconnect it in the server's settings, then connect it again.".into(),
        ),
        Some(ErrorCode::BadVersion) => ApiError::Network(
            "The app and the server have different versions of Wired: update both.".into(),
        ),
        _ => ApiError::Network(format!("Wired: {error:#}")),
    }
}

fn unsaved(error: io::Error) -> ApiError {
    ApiError::Network(format!("Couldn't keep the device's Wired key: {error}"))
}

fn private_dir(dir: &Path) -> io::Result<()> {
    let mut builder = fs::DirBuilder::new();
    builder.recursive(true);
    #[cfg(unix)]
    std::os::unix::fs::DirBuilderExt::mode(&mut builder, 0o700);
    builder.create(dir)
}

fn forget(dir: &Path) -> Result<(), ApiError> {
    for removed in [
        fs::remove_file(device_file(dir)),
        fs::remove_dir_all(node_dir(dir)),
    ] {
        match removed {
            Err(error) if error.kind() != io::ErrorKind::NotFound => return Err(unsaved(error)),
            _ => {}
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sends_only_the_joined_server_and_wired_names_over_wired() {
        let device = WiredDevice {
            server: "http://192.168.1.20:8787".into(),
            name: "phone-3f2a1c".into(),
            node: "box".into(),
        };
        let to = |url: &str| target(&device, &Url::parse(url).unwrap());
        assert_eq!(
            to("http://192.168.1.20:8787/v1/a/robin/me").as_deref(),
            Some("box")
        );
        assert_eq!(
            to("ws://192.168.1.20:8787/v1/a/robin/connect").as_deref(),
            Some("box")
        );
        assert_eq!(
            to("http://nudge.robin.wired/v1/a").as_deref(),
            Some("robin")
        );
        // Another port, scheme or host is another server.
        assert_eq!(to("http://192.168.1.20:9000/v1/a"), None);
        assert_eq!(to("https://192.168.1.20:8787/v1/a"), None);
        assert_eq!(to("https://robin.exe.xyz/v1/a"), None);
        assert_eq!(to("https://api.box.wired.com/"), None);
        assert_eq!(to("http://files.box.wired/"), None);
    }
}
