//! Minimal SOCKS5 CONNECT server forwarding through Arti.
//!
//! This is the CEF integration point proven in the earlier window spike:
//! the Tor request context is pointed at `socks5://127.0.0.1:19051` and
//! every CONNECT (domain or IP literal) becomes a Tor stream via
//! `TorClient::connect`, so DNS resolution happens at the exit / rendezvous
//! side, never locally. No UDP ASSOCIATE, no BIND, no auth (loopback only).

use anyhow::{bail, Context, Result};
use crate::OxideTorClient;
use futures::io::{AsyncReadExt as FuturesReadExt, AsyncWriteExt as FuturesWriteExt};
use std::net::{Ipv4Addr, Ipv6Addr};
use std::sync::Arc;
use std::time::Duration;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream};

pub const SOCKS_ADDR: &str = "127.0.0.1:19051";

const VER: u8 = 0x05;
const CMD_CONNECT: u8 = 0x01;
const ATYP_IPV4: u8 = 0x01;
const ATYP_DOMAIN: u8 = 0x03;
const ATYP_IPV6: u8 = 0x04;

// SOCKS5 reply codes (RFC 1928 §6).
const REP_OK: u8 = 0x00;
const REP_GENERAL_FAILURE: u8 = 0x01;
const REP_HOST_UNREACHABLE: u8 = 0x04;
const REP_COMMAND_NOT_SUPPORTED: u8 = 0x07;
const REP_ATYP_NOT_SUPPORTED: u8 = 0x08;

/// Pure greeting validation: SOCKS5 and the "no authentication" method (0x00)
/// must be offered. Returns the method to select, or 0xFF (none acceptable).
pub fn select_method(version: u8, methods: &[u8]) -> u8 {
    if version != VER {
        return 0xFF;
    }
    if methods.contains(&0x00) {
        0x00
    } else {
        0xFF
    }
}

/// Pure target parsing from the address bytes that follow the request header
/// (`VER CMD RSV ATYP`). For domains, `addr` includes the leading length byte;
/// for IP literals it is exactly 4/16 bytes. `port` is the trailing 2 bytes.
pub fn parse_target(atyp: u8, addr: &[u8], port: [u8; 2]) -> Result<(String, u16), u8> {
    let port = u16::from_be_bytes(port);
    if port == 0 {
        return Err(REP_GENERAL_FAILURE);
    }
    let host = match atyp {
        ATYP_IPV4 => {
            let bytes: [u8; 4] = addr.try_into().map_err(|_| REP_GENERAL_FAILURE)?;
            Ipv4Addr::from(bytes).to_string()
        }
        ATYP_IPV6 => {
            let bytes: [u8; 16] = addr.try_into().map_err(|_| REP_GENERAL_FAILURE)?;
            Ipv6Addr::from(bytes).to_string()
        }
        ATYP_DOMAIN => {
            let (&len, name) = addr.split_first().ok_or(REP_GENERAL_FAILURE)?;
            if len == 0 || name.len() != len as usize {
                return Err(REP_GENERAL_FAILURE);
            }
            let name = std::str::from_utf8(name).map_err(|_| REP_GENERAL_FAILURE)?;
            if name.is_empty() || name.contains(|c: char| c.is_whitespace() || c == '\0') {
                return Err(REP_GENERAL_FAILURE);
            }
            name.to_owned()
        }
        _ => return Err(REP_ATYP_NOT_SUPPORTED),
    };
    Ok((host, port))
}

fn reply(code: u8) -> [u8; 10] {
    // VER REP RSV ATYP=ipv4 BND.ADDR=0.0.0.0 BND.PORT=0 (bound addr is
    // meaningless for a Tor stream; Chromium accepts 0.0.0.0:0).
    [VER, code, 0x00, ATYP_IPV4, 0, 0, 0, 0, 0, 0]
}

/// Serve SOCKS5 on `addr` until the task is aborted / process ends.
pub async fn serve(tor: Arc<OxideTorClient>, addr: &str) -> Result<()> {
    let listener = TcpListener::bind(addr)
        .await
        .with_context(|| format!("binding SOCKS5 listener on {addr}"))?;
    println!("OXIDE-TOR socks listening on {addr} (CONNECT only, no-auth, loopback)");
    loop {
        let (stream, peer) = listener.accept().await.context("SOCKS accept")?;
        let tor = Arc::clone(&tor);
        tokio::spawn(async move {
            if let Err(e) = handle(stream, tor).await {
                eprintln!("OXIDE-TOR socks {peer} error: {e:#}");
            }
        });
    }
}

async fn handle(mut client: TcpStream, tor: Arc<OxideTorClient>) -> Result<()> {
    // --- Greeting: VER NMETHODS METHODS... (read_exact tolerates splits) ---
    let mut head = [0u8; 2];
    client.read_exact(&mut head).await.context("socks greeting")?;
    let mut methods = vec![0u8; head[1] as usize];
    client.read_exact(&mut methods).await.context("socks methods")?;
    let method = select_method(head[0], &methods);
    client.write_all(&[VER, method]).await?;
    if method == 0xFF {
        bail!("no acceptable SOCKS auth method (ver={} methods={methods:?})", head[0]);
    }

    // --- Request: VER CMD RSV ATYP DST.ADDR DST.PORT ---
    let mut req = [0u8; 4];
    client.read_exact(&mut req).await.context("socks request")?;
    if req[0] != VER {
        let _ = client.write_all(&reply(REP_GENERAL_FAILURE)).await;
        bail!("bad SOCKS version {}", req[0]);
    }
    if req[1] != CMD_CONNECT {
        let _ = client.write_all(&reply(REP_COMMAND_NOT_SUPPORTED)).await;
        bail!("unsupported SOCKS command {}", req[1]);
    }
    let atyp = req[3];
    let addr: Vec<u8> = match atyp {
        ATYP_IPV4 => read_n(&mut client, 4).await?,
        ATYP_IPV6 => read_n(&mut client, 16).await?,
        ATYP_DOMAIN => {
            let mut len = [0u8; 1];
            client.read_exact(&mut len).await.context("socks domain len")?;
            let mut buf = vec![len[0]];
            buf.extend_from_slice(&read_n(&mut client, len[0] as usize).await?);
            buf
        }
        _ => {
            let _ = client.write_all(&reply(REP_ATYP_NOT_SUPPORTED)).await;
            bail!("unsupported SOCKS atyp {atyp}");
        }
    };
    let mut port = [0u8; 2];
    client.read_exact(&mut port).await.context("socks port")?;
    let (host, port) = match parse_target(atyp, &addr, port) {
        Ok(t) => t,
        Err(code) => {
            let _ = client.write_all(&reply(code)).await;
            bail!("bad SOCKS target (atyp={atyp})");
        }
    };

    // --- Open the Tor stream, then answer the CONNECT ---
    println!("OXIDE-TOR socks CONNECT {host}:{port}");
    let tor_stream = match tokio::time::timeout(
        Duration::from_secs(60),
        tor.connect((host.as_str(), port)),
    )
    .await
    {
        Ok(Ok(s)) => s,
        Ok(Err(e)) => {
            let _ = client.write_all(&reply(REP_HOST_UNREACHABLE)).await;
            bail!("tor connect {host}:{port} failed: {e}");
        }
        Err(_) => {
            let _ = client.write_all(&reply(REP_HOST_UNREACHABLE)).await;
            bail!("tor connect {host}:{port} timed out after 60s");
        }
    };
    client.write_all(&reply(REP_OK)).await.context("socks reply")?;
    client.flush().await.ok();

    // --- Bidirectional copy with half-close propagation ---
    // DataStream is futures-io; the client socket is tokio-io. Copy manually
    // in both directions instead of pulling in a compat shim.
    let (mut client_read, mut client_write) = client.into_split();
    let (mut tor_read, mut tor_write) = FuturesReadExt::split(tor_stream);

    let up = tokio::spawn(async move {
        let mut buf = [0u8; 8192];
        let mut total = 0u64;
        loop {
            match client_read.read(&mut buf).await {
                Ok(0) => break,
                Ok(n) => {
                    if tor_write.write_all(&buf[..n]).await.is_err() {
                        break;
                    }
                    // Arti buffers; flush so request bytes actually leave.
                    if tor_write.flush().await.is_err() {
                        break;
                    }
                    total += n as u64;
                }
                Err(_) => break,
            }
        }
        let _ = tor_write.close().await;
        total
    });
    let down = tokio::spawn(async move {
        let mut buf = [0u8; 8192];
        let mut total = 0u64;
        loop {
            match tor_read.read(&mut buf).await {
                Ok(0) => break,
                Ok(n) => {
                    if client_write.write_all(&buf[..n]).await.is_err() {
                        break;
                    }
                    total += n as u64;
                }
                Err(_) => break,
            }
        }
        let _ = client_write.shutdown().await;
        total
    });
    let (up_bytes, down_bytes) = tokio::join!(up, down);
    println!(
        "OXIDE-TOR socks done {host}:{port} up={} down={}",
        up_bytes.unwrap_or(0),
        down_bytes.unwrap_or(0)
    );
    Ok(())
}

async fn read_n(client: &mut TcpStream, n: usize) -> Result<Vec<u8>> {
    let mut buf = vec![0u8; n];
    client.read_exact(&mut buf).await.context("socks address")?;
    Ok(buf)
}

/// Self-test: speak SOCKS5 to our own listener exactly as CEF would, fetch
/// `http://api.ipify.org/` through it and return the exit IP body.
pub async fn self_test(addr: &str) -> Result<String> {
    let mut s = TcpStream::connect(addr)
        .await
        .with_context(|| format!("self-test connect to {addr}"))?;
    // Greeting: VER=5, 1 method, no-auth.
    s.write_all(&[VER, 0x01, 0x00]).await?;
    let mut greet = [0u8; 2];
    s.read_exact(&mut greet).await.context("self-test greeting reply")?;
    if greet != [VER, 0x00] {
        bail!("self-test greeting reply {greet:?}, expected [5, 0]");
    }
    // CONNECT api.ipify.org:80 (domain form — resolution must stay remote).
    let host = b"api.ipify.org";
    let mut req = vec![VER, CMD_CONNECT, 0x00, ATYP_DOMAIN, host.len() as u8];
    req.extend_from_slice(host);
    req.extend_from_slice(&80u16.to_be_bytes());
    s.write_all(&req).await?;
    let mut rep = [0u8; 10];
    s.read_exact(&mut rep).await.context("self-test connect reply")?;
    if rep[0] != VER || rep[1] != REP_OK {
        bail!("self-test CONNECT reply {rep:?}, expected success");
    }
    s.write_all(b"GET / HTTP/1.0\r\nHost: api.ipify.org\r\nConnection: close\r\n\r\n")
        .await?;
    let mut body = Vec::new();
    tokio::time::timeout(Duration::from_secs(60), s.read_to_end(&mut body))
        .await
        .context("self-test read timed out")??;
    let text = String::from_utf8_lossy(&body);
    let ip = text
        .split("\r\n\r\n")
        .nth(1)
        .unwrap_or("")
        .trim()
        .to_owned();
    if ip.is_empty() {
        bail!("self-test empty body; raw response: {text:?}");
    }
    Ok(ip)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn greeting_selects_no_auth() {
        assert_eq!(select_method(5, &[0x00]), 0x00);
        assert_eq!(select_method(5, &[0x02, 0x00]), 0x00);
        assert_eq!(select_method(5, &[0x02]), 0xFF);
        assert_eq!(select_method(5, &[]), 0xFF);
        assert_eq!(select_method(4, &[0x00]), 0xFF);
    }

    #[test]
    fn parse_domain_target() {
        let mut addr = vec![13u8];
        addr.extend_from_slice(b"api.ipify.org");
        assert_eq!(
            parse_target(ATYP_DOMAIN, &addr, 80u16.to_be_bytes()).unwrap(),
            ("api.ipify.org".to_string(), 80)
        );
        // Length mismatch and empty names are rejected.
        assert!(parse_target(ATYP_DOMAIN, &[5, b'a'], 80u16.to_be_bytes()).is_err());
        assert!(parse_target(ATYP_DOMAIN, &[0], 80u16.to_be_bytes()).is_err());
        assert!(parse_target(ATYP_DOMAIN, &[3, b'a', b' ', b'b'], 80u16.to_be_bytes()).is_err());
    }

    #[test]
    fn parse_ip_targets() {
        assert_eq!(
            parse_target(ATYP_IPV4, &[1, 2, 3, 4], 443u16.to_be_bytes()).unwrap(),
            ("1.2.3.4".to_string(), 443)
        );
        let v6 = Ipv6Addr::LOCALHOST.octets();
        assert_eq!(
            parse_target(ATYP_IPV6, &v6, 9050u16.to_be_bytes()).unwrap(),
            ("::1".to_string(), 9050)
        );
        assert!(parse_target(ATYP_IPV4, &[1, 2, 3], 80u16.to_be_bytes()).is_err());
    }

    #[test]
    fn parse_rejects_bad_atyp_and_zero_port() {
        assert_eq!(
            parse_target(0x02, &[1, 2, 3, 4], 80u16.to_be_bytes()),
            Err(REP_ATYP_NOT_SUPPORTED)
        );
        assert!(parse_target(ATYP_IPV4, &[1, 2, 3, 4], [0, 0]).is_err());
    }
}
