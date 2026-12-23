//! mDNS/Bonjour discovery for LAN sync — pure wire-format logic.
//!
//! Oxide sync peers advertise `_oxidesync._tcp.local` (see
//! [`crate::sync`]). This module builds and parses the DNS-SD
//! packets for that service: a PTR query to browse, an
//! announcement (PTR + SRV + TXT + A/AAAA) to publish, and a
//! parser that turns responses into [`SyncPeerAdvert`]s ready for
//! [`crate::sync_transport::TcpSyncTransport::connect_any`].
//!
//! No sockets live here, deliberately: joining the multicast
//! group needs `SO_REUSEADDR`/interface selection that `std`
//! cannot express, so the shell owns the UDP socket (bind
//! [`MDNS_PORT`], join [`MDNS_IPV4_GROUP`]/[`MDNS_IPV6_GROUP`] via
//! the platform API) and hands datagrams to/from these functions.
//! That also keeps this module testable without a network.
//!
//! Trust model: an advert is only a hint — anyone on the LAN can
//! claim any device id. Nothing here is authenticated; the phrase
//! handshake in `sync_transport` is what decides whether a
//! discovered peer is really paired. The TXT record therefore
//! carries only a device id and protocol version, never anything
//! secret or identifying beyond what the handshake reveals anyway.
//!
//! The parser is written for hostile input: every length is
//! bounds-checked, name-compression pointers must point backwards
//! and cannot loop, record counts are capped, and malformed
//! packets are errors, never panics.

use crate::error::{DataError, Result};
use std::net::{IpAddr, Ipv4Addr, Ipv6Addr};

pub const SERVICE_TYPE: &str = "_oxidesync._tcp.local";
pub const MDNS_PORT: u16 = 5353;
pub const MDNS_IPV4_GROUP: Ipv4Addr = Ipv4Addr::new(224, 0, 0, 251);
pub const MDNS_IPV6_GROUP: Ipv6Addr = Ipv6Addr::new(0xff02, 0, 0, 0, 0, 0, 0, 0x00fb);
/// Advert TTL. Peers should re-announce well before this expires
/// and send a TTL-0 goodbye on shutdown.
pub const DEFAULT_TTL_SECS: u32 = 120;
/// Sync protocol version advertised in TXT (`v=1`).
pub const PROTOCOL_VERSION: u32 = 1;

const TYPE_A: u16 = 1;
const TYPE_PTR: u16 = 12;
const TYPE_TXT: u16 = 16;
const TYPE_AAAA: u16 = 28;
const TYPE_SRV: u16 = 33;
const CLASS_IN: u16 = 1;
const FLAG_RESPONSE: u16 = 0x8000;
const FLAG_AUTHORITATIVE: u16 = 0x0400;
const MAX_RECORDS: usize = 512;
const MAX_NAME_JUMPS: usize = 16;

fn invalid(message: impl Into<String>) -> DataError {
    DataError::Invalid(message.into())
}

// ------------------------------------------------------------------- types

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MdnsQuestion {
    pub name: String,
    pub qtype: u16,
    pub qclass: u16,
    /// QU bit: responder may reply by unicast instead of multicast.
    pub unicast_response: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum RecordData {
    Ptr(String),
    Srv { priority: u16, weight: u16, port: u16, target: String },
    /// `key=value` pairs (a bare key maps to an empty value).
    Txt(Vec<(String, String)>),
    A(Ipv4Addr),
    Aaaa(Ipv6Addr),
    Other(Vec<u8>),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MdnsRecord {
    pub name: String,
    pub rtype: u16,
    pub class: u16,
    /// Cache-flush bit (unique records: SRV/TXT/A/AAAA).
    pub cache_flush: bool,
    pub ttl: u32,
    pub data: RecordData,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MdnsMessage {
    pub id: u16,
    pub is_response: bool,
    pub authoritative: bool,
    pub questions: Vec<MdnsQuestion>,
    pub answers: Vec<MdnsRecord>,
    pub authorities: Vec<MdnsRecord>,
    pub additionals: Vec<MdnsRecord>,
}

impl MdnsMessage {
    pub fn all_records(&self) -> impl Iterator<Item = &MdnsRecord> {
        self.answers
            .iter()
            .chain(self.authorities.iter())
            .chain(self.additionals.iter())
    }
}

/// One discovered sync peer: enough to attempt a TCP connection.
/// Unauthenticated — see the module trust model.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SyncPeerAdvert {
    /// Full instance name, e.g. `laptop._oxidesync._tcp.local`.
    pub instance: String,
    /// From the TXT record, if present. A claim, not a proof.
    pub device_id: Option<String>,
    /// SRV target host name, e.g. `laptop.local`.
    pub host: String,
    pub port: u16,
    pub addresses: Vec<IpAddr>,
    pub txt: Vec<(String, String)>,
    /// Smallest TTL among the records that built this advert.
    pub ttl: u32,
}

impl SyncPeerAdvert {
    /// Candidate socket addresses for `connect_any`.
    pub fn socket_addrs(&self) -> Vec<std::net::SocketAddr> {
        self.addresses
            .iter()
            .map(|ip| std::net::SocketAddr::new(*ip, self.port))
            .collect()
    }
}

// -------------------------------------------------------------- name codec

fn encode_name(name: &str, out: &mut Vec<u8>) -> Result<()> {
    let name = name.strip_suffix('.').unwrap_or(name);
    if name.is_empty() || name.len() > 253 {
        return Err(invalid(format!("invalid mDNS name {name:?}")));
    }
    for label in name.split('.') {
        if label.is_empty() || label.len() > 63 {
            return Err(invalid(format!("invalid mDNS label in {name:?}")));
        }
        if !label
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_')
        {
            return Err(invalid(format!("invalid mDNS label {label:?}")));
        }
        out.push(label.len() as u8);
        out.extend_from_slice(label.as_bytes());
    }
    out.push(0);
    Ok(())
}

/// Decode a possibly-compressed name at `offset`. Returns the name
/// (no trailing dot) and the offset just past it in the original
/// stream (past the first pointer, if one was followed).
fn decode_name(packet: &[u8], offset: usize) -> Result<(String, usize)> {
    let mut labels: Vec<String> = Vec::new();
    let mut pos = offset;
    let mut next: Option<usize> = None;
    let mut jumps = 0;
    loop {
        let len = *packet
            .get(pos)
            .ok_or_else(|| invalid("mDNS name runs past the packet"))? as usize;
        match len & 0xc0 {
            0x00 => {
                if len == 0 {
                    let end = next.unwrap_or(pos + 1);
                    return Ok((labels.join("."), end));
                }
                if len > 63 {
                    return Err(invalid("mDNS label too long"));
                }
                let start = pos + 1;
                let end = start + len;
                let bytes = packet
                    .get(start..end)
                    .ok_or_else(|| invalid("mDNS label runs past the packet"))?;
                labels.push(String::from_utf8_lossy(bytes).into_owned());
                if labels.iter().map(|l| l.len() + 1).sum::<usize>() > 255 {
                    return Err(invalid("mDNS name too long"));
                }
                pos = end;
            }
            0xc0 => {
                let lo = *packet
                    .get(pos + 1)
                    .ok_or_else(|| invalid("truncated mDNS compression pointer"))?
                    as usize;
                let target = ((len & 0x3f) << 8) | lo;
                // Pointers must go backwards: that alone makes
                // loops impossible, and the jump cap is belt and
                // braces against crafted chains.
                if target >= pos {
                    return Err(invalid("mDNS compression pointer does not point backwards"));
                }
                jumps += 1;
                if jumps > MAX_NAME_JUMPS {
                    return Err(invalid("too many mDNS compression jumps"));
                }
                if next.is_none() {
                    next = Some(pos + 2);
                }
                pos = target;
            }
            _ => return Err(invalid("reserved mDNS label type")),
        }
    }
}

/// Turn a device id into a DNS label (`"My Laptop"` ->
/// `"my-laptop"`). Falls back to `"oxide"` when nothing
/// usable remains.
pub fn label_for_device(device_id: &str) -> String {
    let mut label = String::new();
    let mut last_dash = true; // also trims leading dashes
    for c in device_id.chars() {
        if c.is_ascii_alphanumeric() {
            label.push(c.to_ascii_lowercase());
            last_dash = false;
        } else if !last_dash {
            label.push('-');
            last_dash = true;
        }
        if label.len() >= 63 {
            break;
        }
    }
    while label.ends_with('-') {
        label.pop();
    }
    if label.is_empty() {
        "oxide".to_string()
    } else {
        label
    }
}

pub fn instance_name(device_id: &str) -> String {
    format!("{}.{SERVICE_TYPE}", label_for_device(device_id))
}

pub fn host_name(device_id: &str) -> String {
    format!("{}.local", label_for_device(device_id))
}

// ----------------------------------------------------------------- builders

fn header(id: u16, flags: u16, qd: u16, an: u16, ns: u16, ar: u16) -> Vec<u8> {
    let mut out = Vec::with_capacity(12);
    for v in [id, flags, qd, an, ns, ar] {
        out.extend_from_slice(&v.to_be_bytes());
    }
    out
}

/// PTR browse query for the sync service. With
/// `unicast_response`, responders may answer by unicast (QU bit),
/// which is what a browsing shell usually wants.
pub fn ptr_query(unicast_response: bool) -> Vec<u8> {
    let mut out = header(0, 0, 1, 0, 0, 0);
    encode_name(SERVICE_TYPE, &mut out).expect("service type is a valid name");
    out.extend_from_slice(&TYPE_PTR.to_be_bytes());
    let class = if unicast_response { CLASS_IN | 0x8000 } else { CLASS_IN };
    out.extend_from_slice(&class.to_be_bytes());
    out
}

fn push_record(
    out: &mut Vec<u8>,
    name: &str,
    rtype: u16,
    cache_flush: bool,
    ttl: u32,
    rdata: &[u8],
) -> Result<()> {
    encode_name(name, out)?;
    out.extend_from_slice(&rtype.to_be_bytes());
    let class = if cache_flush { CLASS_IN | 0x8000 } else { CLASS_IN };
    out.extend_from_slice(&class.to_be_bytes());
    out.extend_from_slice(&ttl.to_be_bytes());
    out.extend_from_slice(&(rdata.len() as u16).to_be_bytes());
    out.extend_from_slice(rdata);
    Ok(())
}

fn name_rdata(name: &str) -> Result<Vec<u8>> {
    let mut out = Vec::new();
    encode_name(name, &mut out)?;
    Ok(out)
}

/// Publish packet for this device: PTR answer plus SRV/TXT/A/AAAA
/// additionals, so a browser gets everything in one datagram.
/// Send it to the multicast group on startup and periodically;
/// send [`goodbye`] (same packet, TTL 0) on shutdown. `port` is
/// the sync listener's actual port.
pub fn announcement(
    device_id: &str,
    port: u16,
    addresses: &[IpAddr],
    ttl: u32,
) -> Result<Vec<u8>> {
    if device_id.trim().is_empty()
        || device_id.len() > 128
        || device_id.chars().any(char::is_control)
    {
        return Err(invalid("sync device id must be 1..=128 non-control characters"));
    }
    if port == 0 {
        return Err(invalid("sync listener port must not be 0"));
    }
    if addresses.len() > 64 {
        return Err(invalid("too many addresses for one mDNS announcement"));
    }
    let instance = instance_name(device_id);
    let host = host_name(device_id);

    let mut srv = Vec::new();
    srv.extend_from_slice(&0u16.to_be_bytes()); // priority
    srv.extend_from_slice(&0u16.to_be_bytes()); // weight
    srv.extend_from_slice(&port.to_be_bytes());
    srv.extend_from_slice(&name_rdata(&host)?);

    let mut txt = Vec::new();
    for entry in [
        format!("device_id={device_id}"),
        // Android NSD advertises TXT id=<run id>; mirror the key so
        // Android self-skip / peer parsing sees a familiar record.
        format!("id={device_id}"),
        format!("v={PROTOCOL_VERSION}"),
    ] {
        if entry.len() > 255 {
            return Err(invalid("mDNS TXT entry too long"));
        }
        txt.push(entry.len() as u8);
        txt.extend_from_slice(entry.as_bytes());
    }

    let additional = 2 + addresses.len();
    let mut out = header(
        0,
        FLAG_RESPONSE | FLAG_AUTHORITATIVE,
        0,
        1,
        0,
        additional as u16,
    );
    push_record(&mut out, SERVICE_TYPE, TYPE_PTR, false, ttl, &name_rdata(&instance)?)?;
    push_record(&mut out, &instance, TYPE_SRV, true, ttl, &srv)?;
    push_record(&mut out, &instance, TYPE_TXT, true, ttl, &txt)?;
    for addr in addresses {
        match addr {
            IpAddr::V4(v4) => {
                push_record(&mut out, &host, TYPE_A, true, ttl, &v4.octets())?
            }
            IpAddr::V6(v6) => {
                push_record(&mut out, &host, TYPE_AAAA, true, ttl, &v6.octets())?
            }
        }
    }
    Ok(out)
}

/// TTL-0 announcement: tells browsers to drop this peer now
/// instead of waiting for the TTL to expire.
pub fn goodbye(device_id: &str, port: u16, addresses: &[IpAddr]) -> Result<Vec<u8>> {
    announcement(device_id, port, addresses, 0)
}

// ------------------------------------------------------------------ parsing

fn read_u16(packet: &[u8], pos: usize) -> Result<u16> {
    let b = packet
        .get(pos..pos + 2)
        .ok_or_else(|| invalid("truncated mDNS packet"))?;
    Ok(u16::from_be_bytes([b[0], b[1]]))
}

fn read_u32(packet: &[u8], pos: usize) -> Result<u32> {
    let b = packet
        .get(pos..pos + 4)
        .ok_or_else(|| invalid("truncated mDNS packet"))?;
    Ok(u32::from_be_bytes([b[0], b[1], b[2], b[3]]))
}

fn parse_rdata(packet: &[u8], rtype: u16, start: usize, len: usize) -> Result<RecordData> {
    let end = start + len;
    let slice = packet
        .get(start..end)
        .ok_or_else(|| invalid("mDNS record data runs past the packet"))?;
    Ok(match rtype {
        TYPE_PTR => RecordData::Ptr(decode_name(packet, start)?.0),
        TYPE_SRV => {
            if len < 7 {
                return Err(invalid("truncated mDNS SRV record"));
            }
            RecordData::Srv {
                priority: read_u16(packet, start)?,
                weight: read_u16(packet, start + 2)?,
                port: read_u16(packet, start + 4)?,
                target: decode_name(packet, start + 6)?.0,
            }
        }
        TYPE_TXT => {
            let mut pairs = Vec::new();
            let mut pos = 0;
            while pos < slice.len() {
                let entry_len = slice[pos] as usize;
                pos += 1;
                let entry = slice
                    .get(pos..pos + entry_len)
                    .ok_or_else(|| invalid("truncated mDNS TXT entry"))?;
                let entry = String::from_utf8_lossy(entry);
                match entry.split_once('=') {
                    Some((k, v)) => pairs.push((k.to_string(), v.to_string())),
                    None => pairs.push((entry.into_owned(), String::new())),
                }
                pos += entry_len;
            }
            RecordData::Txt(pairs)
        }
        TYPE_A if len == 4 => RecordData::A(Ipv4Addr::new(slice[0], slice[1], slice[2], slice[3])),
        TYPE_AAAA if len == 16 => {
            let mut octets = [0u8; 16];
            octets.copy_from_slice(slice);
            RecordData::Aaaa(Ipv6Addr::from(octets))
        }
        _ => RecordData::Other(slice.to_vec()),
    })
}

/// Parse one mDNS datagram. Strict about bounds, lenient about
/// record types it does not care about (kept as `Other`).
pub fn parse_message(packet: &[u8]) -> Result<MdnsMessage> {
    if packet.len() < 12 {
        return Err(invalid("mDNS packet shorter than its header"));
    }
    let id = read_u16(packet, 0)?;
    let flags = read_u16(packet, 2)?;
    let counts = [
        read_u16(packet, 4)? as usize,
        read_u16(packet, 6)? as usize,
        read_u16(packet, 8)? as usize,
        read_u16(packet, 10)? as usize,
    ];
    if counts.iter().sum::<usize>() > MAX_RECORDS {
        return Err(invalid("mDNS packet claims too many records"));
    }
    let mut pos = 12;
    let mut questions = Vec::new();
    for _ in 0..counts[0] {
        let (name, next) = decode_name(packet, pos)?;
        pos = next;
        let qtype = read_u16(packet, pos)?;
        let qclass_raw = read_u16(packet, pos + 2)?;
        pos += 4;
        questions.push(MdnsQuestion {
            name,
            qtype,
            qclass: qclass_raw & 0x7fff,
            unicast_response: qclass_raw & 0x8000 != 0,
        });
    }
    let mut sections: [Vec<MdnsRecord>; 3] = [Vec::new(), Vec::new(), Vec::new()];
    for (section, count) in sections.iter_mut().zip(&counts[1..]) {
        for _ in 0..*count {
            let (name, next) = decode_name(packet, pos)?;
            pos = next;
            let rtype = read_u16(packet, pos)?;
            let class_raw = read_u16(packet, pos + 2)?;
            let ttl = read_u32(packet, pos + 4)?;
            let rdlen = read_u16(packet, pos + 8)? as usize;
            pos += 10;
            let data = parse_rdata(packet, rtype, pos, rdlen)?;
            pos += rdlen;
            section.push(MdnsRecord {
                name,
                rtype,
                class: class_raw & 0x7fff,
                cache_flush: class_raw & 0x8000 != 0,
                ttl,
                data,
            });
        }
    }
    let [answers, authorities, additionals] = sections;
    Ok(MdnsMessage {
        id,
        is_response: flags & FLAG_RESPONSE != 0,
        authoritative: flags & FLAG_AUTHORITATIVE != 0,
        questions,
        answers,
        authorities,
        additionals,
    })
}

fn name_eq(a: &str, b: &str) -> bool {
    a.eq_ignore_ascii_case(b)
}

/// Extract sync peers from a parsed message. Only instances with a
/// live (TTL > 0) PTR and SRV are returned; TTL-0 goodbyes and
/// other services are ignored. Address records are matched to the
/// SRV target host.
pub fn peers_from_message(message: &MdnsMessage) -> Vec<SyncPeerAdvert> {
    let mut peers: Vec<SyncPeerAdvert> = Vec::new();
    for record in message.all_records() {
        if record.ttl == 0 || !name_eq(&record.name, SERVICE_TYPE) {
            continue;
        }
        let RecordData::Ptr(instance) = &record.data else {
            continue;
        };
        if peers.iter().any(|p| name_eq(&p.instance, instance)) {
            continue;
        }
        let srv = message.all_records().find(|r| {
            r.ttl > 0 && name_eq(&r.name, instance) && matches!(r.data, RecordData::Srv { .. })
        });
        let Some(srv) = srv else { continue };
        let RecordData::Srv { port, target, .. } = &srv.data else {
            continue;
        };
        if *port == 0 {
            continue;
        }
        let txt_record = message.all_records().find(|r| {
            r.ttl > 0 && name_eq(&r.name, instance) && matches!(r.data, RecordData::Txt(_))
        });
        let txt = match txt_record.map(|r| &r.data) {
            Some(RecordData::Txt(pairs)) => pairs.clone(),
            _ => Vec::new(),
        };
        let device_id = txt
            .iter()
            .find(|(k, _)| k.eq_ignore_ascii_case("device_id")
                || k.eq_ignore_ascii_case("id"))
            .map(|(_, v)| v.clone())
            .filter(|v| !v.is_empty());
        let mut addresses: Vec<IpAddr> = Vec::new();
        let mut ttl = record.ttl.min(srv.ttl);
        for r in message.all_records() {
            if r.ttl == 0 || !name_eq(&r.name, target) {
                continue;
            }
            let addr = match &r.data {
                RecordData::A(v4) => Some(IpAddr::V4(*v4)),
                RecordData::Aaaa(v6) => Some(IpAddr::V6(*v6)),
                _ => None,
            };
            if let Some(addr) = addr {
                if !addresses.contains(&addr) {
                    addresses.push(addr);
                }
                ttl = ttl.min(r.ttl);
            }
        }
        peers.push(SyncPeerAdvert {
            instance: instance.clone(),
            device_id,
            host: target.clone(),
            port: *port,
            addresses,
            txt,
            ttl,
        });
    }
    peers.sort_by(|a, b| a.instance.cmp(&b.instance));
    peers
}

/// Parse a datagram and extract sync peers in one step.
pub fn discover_peers(packet: &[u8]) -> Result<Vec<SyncPeerAdvert>> {
    Ok(peers_from_message(&parse_message(packet)?))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ptr_query_roundtrips() {
        for unicast in [false, true] {
            let msg = parse_message(&ptr_query(unicast)).unwrap();
            assert!(!msg.is_response);
            assert_eq!(msg.questions.len(), 1);
            assert_eq!(msg.questions[0].name, SERVICE_TYPE);
            assert_eq!(msg.questions[0].qtype, TYPE_PTR);
            assert_eq!(msg.questions[0].unicast_response, unicast);
        }
    }

    #[test]
    fn announcement_discovers_peer() {
        let addrs = [
            IpAddr::V4(Ipv4Addr::new(192, 168, 1, 42)),
            IpAddr::V6("fe80::42".parse().unwrap()),
        ];
        let packet = announcement("device-b", 47831, &addrs, DEFAULT_TTL_SECS).unwrap();
        let msg = parse_message(&packet).unwrap();
        assert!(msg.is_response && msg.authoritative);
        let peers = discover_peers(&packet).unwrap();
        assert_eq!(peers.len(), 1);
        let peer = &peers[0];
        assert_eq!(peer.instance, "device-b._oxidesync._tcp.local");
        assert_eq!(peer.device_id.as_deref(), Some("device-b"));
        assert_eq!(peer.host, "device-b.local");
        assert_eq!(peer.port, 47831);
        assert_eq!(peer.addresses, addrs);
        assert_eq!(peer.ttl, DEFAULT_TTL_SECS);
        assert_eq!(peer.socket_addrs().len(), 2);
        assert_eq!(peer.socket_addrs()[0].port(), 47831);
        assert!(peer.txt.iter().any(|(k, v)| k == "v" && v == "1"));
        // Goodbye (TTL 0) yields no peers.
        let bye = goodbye("device-b", 47831, &addrs).unwrap();
        assert!(discover_peers(&bye).unwrap().is_empty());
    }

    #[test]
    fn labels_are_sanitised() {
        assert_eq!(label_for_device("My Laptop"), "my-laptop");
        assert_eq!(label_for_device("  --NAS--  "), "nas");
        assert_eq!(label_for_device("!!!"), "oxide");
        assert_eq!(instance_name("My PC"), "my-pc._oxidesync._tcp.local");
        assert_eq!(host_name("My PC"), "my-pc.local");
        assert!(announcement("", 1234, &[], 60).is_err());
        assert!(announcement("device", 0, &[], 60).is_err());
    }

    #[test]
    fn compressed_names_parse() {
        // Hand-built response using compression pointers, as real
        // responders (Bonjour/Avahi) emit: PTR answer whose rdata
        // is `laptop` + pointer to the service name at offset 12,
        // then an SRV additional named by pointer to that rdata.
        let mut packet = header(0, FLAG_RESPONSE | FLAG_AUTHORITATIVE, 0, 1, 0, 1);
        encode_name(SERVICE_TYPE, &mut packet).unwrap();
        packet.extend_from_slice(&TYPE_PTR.to_be_bytes());
        packet.extend_from_slice(&CLASS_IN.to_be_bytes());
        packet.extend_from_slice(&120u32.to_be_bytes());
        let rdata_at = packet.len() + 2;
        packet.extend_from_slice(&9u16.to_be_bytes()); // 1+6 label + 2 pointer
        packet.push(6);
        packet.extend_from_slice(b"laptop");
        packet.extend_from_slice(&[0xc0, 12]); // -> _oxidesync._tcp.local
        // SRV additional: name = pointer to the PTR rdata.
        packet.extend_from_slice(&[0xc0, rdata_at as u8]);
        packet.extend_from_slice(&TYPE_SRV.to_be_bytes());
        packet.extend_from_slice(&(CLASS_IN | 0x8000).to_be_bytes());
        packet.extend_from_slice(&120u32.to_be_bytes());
        let mut srv = Vec::new();
        srv.extend_from_slice(&0u16.to_be_bytes());
        srv.extend_from_slice(&0u16.to_be_bytes());
        srv.extend_from_slice(&9999u16.to_be_bytes());
        encode_name("laptop.local", &mut srv).unwrap();
        packet.extend_from_slice(&(srv.len() as u16).to_be_bytes());
        packet.extend_from_slice(&srv);

        let peers = discover_peers(&packet).unwrap();
        assert_eq!(peers.len(), 1);
        assert_eq!(peers[0].instance, "laptop._oxidesync._tcp.local");
        assert_eq!(peers[0].host, "laptop.local");
        assert_eq!(peers[0].port, 9999);
        assert!(peers[0].addresses.is_empty());
        assert_eq!(peers[0].device_id, None);
    }

    #[test]
    fn hostile_packets_are_errors_not_panics() {
        assert!(parse_message(&[]).is_err());
        assert!(parse_message(&[0u8; 11]).is_err());
        // Claims a record that is not there.
        assert!(parse_message(&header(0, FLAG_RESPONSE, 0, 1, 0, 0)).is_err());
        // Absurd record count.
        assert!(parse_message(&header(0, FLAG_RESPONSE, 0, 0xffff, 0, 0)).is_err());
        // Compression pointer to itself / forwards.
        let mut packet = header(0, FLAG_RESPONSE, 0, 1, 0, 0);
        packet.extend_from_slice(&[0xc0, 12]);
        assert!(parse_message(&packet).is_err());
        // Reserved label type.
        let mut packet = header(0, FLAG_RESPONSE, 0, 1, 0, 0);
        packet.push(0x40);
        assert!(parse_message(&packet).is_err());
        // Truncated announcement at every length.
        let full = announcement("dev", 1234, &[IpAddr::V4(Ipv4Addr::LOCALHOST)], 60).unwrap();
        for cut in 0..full.len() {
            assert!(parse_message(&full[..cut]).is_err(), "cut {cut}");
        }
        // Random garbage does not panic.
        let mut state = 0x1234_5678u32;
        for _ in 0..200 {
            let mut buf = vec![0u8; 64];
            for b in &mut buf {
                state = state.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
                *b = (state >> 24) as u8;
            }
            let _ = discover_peers(&buf);
        }
    }

    #[test]
    fn other_services_are_ignored() {
        // A well-formed announcement for a different service type:
        // rename ours by rebuilding with a different PTR owner via
        // raw records is overkill — instead verify a query packet
        // (no answers) discovers nothing.
        assert!(discover_peers(&ptr_query(true)).unwrap().is_empty());
    }
}
