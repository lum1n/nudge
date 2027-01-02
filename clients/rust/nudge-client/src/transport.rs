//! How requests and sockets leave the device: as `reqwest` and `tokio-tungstenite` send them, or,
//! for a server reached over Wired (`wired.rs`), over a stream of its own to that server.

use std::pin::Pin;
use std::sync::Once;

use hyper_util::rt::TokioIo;
use reqwest::header::HOST;
use reqwest::{RequestBuilder, Response};
use tokio::io::{AsyncRead, AsyncWrite};
use tokio::net::TcpStream;
use tokio_tungstenite::{MaybeTlsStream, WebSocketStream};
use url::{Position, Url};

use crate::api::ApiError;
use crate::wired;

pub(crate) trait Duplex: AsyncRead + AsyncWrite + Send {}
impl<T: AsyncRead + AsyncWrite + Send> Duplex for T {}

type Stream = Pin<Box<dyn Duplex>>;

/// A WebSocket over TCP, TLS or Wired.
pub(crate) type Socket = WebSocketStream<MaybeTlsStream<Stream>>;

impl From<reqwest::Error> for ApiError {
    fn from(error: reqwest::Error) -> Self {
        ApiError::Network(error.to_string())
    }
}

/// Sends `request` and answers with its response, whatever the status.
pub(crate) async fn send(request: RequestBuilder) -> Result<Response, ApiError> {
    let (client, request) = request.build_split();
    let request = request?;
    let Some(name) = wired::wired_target(request.url()) else {
        return Ok(client.execute(request).await?);
    };
    let url = request.url().clone();
    let stream = wired::open(&name).await?;
    let failed = |error: hyper::Error| ApiError::Network(format!("Wired: {error}"));
    let (mut sender, connection) = hyper::client::conn::http1::handshake(TokioIo::new(stream))
        .await
        .map_err(failed)?;
    // Carries the request and its answer, and ends with them.
    tokio::spawn(connection);
    let mut request: http::Request<reqwest::Body> = request.try_into()?;
    // As over TCP: the path in the request line, and the address the app knows the server by.
    *request.uri_mut() = url[Position::BeforePath..Position::AfterQuery]
        .parse()
        .map_err(|_| ApiError::Address(url.to_string()))?;
    let host = url[Position::BeforeHost..Position::AfterPort]
        .parse()
        .map_err(|_| ApiError::Address(url.to_string()))?;
    request.headers_mut().insert(HOST, host);
    let response = sender.send_request(request).await.map_err(failed)?;
    Ok(Response::from(response.map(reqwest::Body::wrap)))
}

/// Opens a WebSocket at `url` (`ws:` or `wss:`).
pub(crate) async fn connect(url: &Url) -> Result<Socket, String> {
    let mut url = url.clone();
    let stream: Stream = match wired::wired_target(&url) {
        Some(name) => {
            // Wired encrypts, and ends at the server itself rather than at a TLS proxy before it.
            let _ = url.set_scheme("ws");
            let stream = wired::open(&name).await;
            Box::pin(stream.map_err(|error| error.to_string())?)
        }
        None => {
            let host = url.host_str().ok_or("No host in the address")?;
            // Without the brackets an IPv6 address has in a URL.
            let host = host.trim_start_matches('[').trim_end_matches(']');
            let port = url
                .port_or_known_default()
                .ok_or("No port in the address")?;
            let tcp = TcpStream::connect((host, port)).await;
            Box::pin(tcp.map_err(|error| error.to_string())?)
        }
    };
    pick_crypto_provider();
    tokio_tungstenite::client_async_tls(url.as_str(), stream)
        .await
        .map(|(socket, _)| socket)
        .map_err(|error| error.to_string())
}

/// `reqwest` brings one cryptography library for TLS and Wired another, and `rustls` doesn't
/// choose between two: without a pick, `tokio-tungstenite` panics at its first `wss:` address.
fn pick_crypto_provider() {
    static PICKED: Once = Once::new();
    PICKED.call_once(|| {
        // An app that picked one already keeps it.
        let _ = rustls::crypto::aws_lc_rs::default_provider().install_default();
    });
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn a_wss_address_fails_to_connect_rather_than_panicking() {
        // Accepts, and isn't a TLS server.
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        tokio::spawn(async move { drop(listener.accept().await) });
        let url = Url::parse(&format!("wss://localhost:{port}/")).unwrap();
        assert!(connect(&url).await.is_err());
    }
}

/// A client for ordinary requests. On Android the system's certificate check needs a Java class
/// set up by the app, and panics without it, so the roots are the built-in ones the sockets use.
pub(crate) fn http_client() -> reqwest::Client {
    #[cfg(target_os = "android")]
    {
        let roots = webpki_root_certs::TLS_SERVER_ROOT_CERTS
            .iter()
            .map(|der| reqwest::Certificate::from_der(der).expect("a built-in certificate"));
        reqwest::Client::builder()
            .tls_certs_only(roots)
            .build()
            .expect("an HTTP client")
    }
    #[cfg(not(target_os = "android"))]
    reqwest::Client::new()
}
