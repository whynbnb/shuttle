use std::collections::{HashMap, HashSet, VecDeque};
use std::path::PathBuf;
use std::sync::{Arc, Mutex};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use super::client::{self, SendFile};
use super::proto::{sanitize_file_name, DeviceInfo};
use super::server::run_server;
use super::{make_info, respond_pending, tls, LsConfig, LsState, PeerEntry};

fn temp_dir(name: &str) -> PathBuf {
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .as_nanos();
    let dir = std::env::temp_dir().join(format!("shuttle_ls_test_{}_{}", name, nanos));
    let _ = std::fs::create_dir_all(&dir);
    dir
}

fn test_state(
    root: &PathBuf,
    alias: &str,
    port: u16,
    discovery_port: u16,
) -> (Arc<Mutex<LsState>>, Arc<super::tls::Identity>) {
    let data_dir = root.join("data");
    let download_dir = root.join("downloads");
    let _ = std::fs::create_dir_all(&data_dir);
    let _ = std::fs::create_dir_all(&download_dir);
    let identity = Arc::new(tls::load_or_create_identity(data_dir.to_str().unwrap()).unwrap());
    let cfg = LsConfig {
        alias: alias.to_string(),
        data_dir: data_dir.to_string_lossy().into_owned(),
        download_dir: download_dir.to_string_lossy().into_owned(),
        device_type: "desktop".to_string(),
        device_model: "Test".to_string(),
        port,
        discovery_port,
    };
    let info = make_info(&cfg, &identity.fingerprint);
    let state = Arc::new(Mutex::new(LsState {
        cfg,
        info,
        fingerprint: identity.fingerprint.clone(),
        identity: identity.clone(),
        peers: HashMap::new(),
        pending: None,
        sessions: HashMap::new(),
        transfers: VecDeque::new(),
        reserved_paths: HashSet::new(),
        temp_files: HashSet::new(),
        discovery_seen: HashMap::new(),
    }));
    (state, identity)
}

async fn wait_for<F>(mut predicate: F, timeout: Duration) -> bool
where
    F: FnMut() -> bool,
{
    let start = std::time::Instant::now();
    loop {
        if predicate() {
            return true;
        }
        if start.elapsed() > timeout {
            return false;
        }
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
}

#[test]
fn certificate_is_well_formed() {
    let root = temp_dir("cert");
    let id = tls::load_or_create_identity(root.to_str().unwrap()).unwrap();
    assert_eq!(id.fingerprint.len(), 64);
    assert!(id
        .fingerprint
        .chars()
        .all(|c| c.is_ascii_hexdigit() && !c.is_ascii_lowercase()));
    assert_eq!(id.fingerprint, tls::sha256_hex(&id.cert_der));
    assert!(tls::server_config(&id).is_ok());
    let cert_path = root.join("localsend_compat").join("cert.der");
    assert_eq!(std::fs::read(&cert_path).unwrap(), id.cert_der);

    // Best-effort validation with openssl when it is installed.
    if let Ok(output) = std::process::Command::new("openssl")
        .args(["x509", "-inform", "DER", "-in"])
        .arg(&cert_path)
        .args(["-noout", "-text"])
        .output()
    {
        if output.status.success() {
            let text = String::from_utf8_lossy(&output.stdout);
            assert!(text.contains("Shuttle LocalSend"), "{}", text);
            assert!(text.contains("ecdsa-with-SHA256"), "{}", text);
        }
        let pem_path = root.join("cert.pem");
        let converted = std::process::Command::new("openssl")
            .args(["x509", "-inform", "DER", "-in"])
            .arg(&cert_path)
            .arg("-out")
            .arg(&pem_path)
            .status()
            .map(|s| s.success())
            .unwrap_or(false);
        if converted {
            let verify = std::process::Command::new("openssl")
                .args(["verify", "-CAfile"])
                .arg(&pem_path)
                .arg(&pem_path)
                .output();
            if let Ok(verify) = verify {
                let out = format!(
                    "{}{}",
                    String::from_utf8_lossy(&verify.stdout),
                    String::from_utf8_lossy(&verify.stderr)
                );
                assert!(verify.status.success(), "openssl verify failed: {}", out);
                assert!(out.contains("OK"), "unexpected openssl output: {}", out);
            }
        }
    }

    // Reloading keeps the same identity/fingerprint.
    let id2 = tls::load_or_create_identity(root.to_str().unwrap()).unwrap();
    assert_eq!(id.fingerprint, id2.fingerprint);
    let _ = std::fs::remove_dir_all(root);
}

#[test]
fn sanitizes_file_names_and_avoids_collisions() {
    assert_eq!(sanitize_file_name("../../etc/passwd"), "passwd");
    assert_eq!(sanitize_file_name(r"C:\tmp\evil.txt"), "evil.txt");
    assert_eq!(sanitize_file_name(".."), "file");
    assert_eq!(sanitize_file_name("a\u{0000}b"), "a b");

    let dir = temp_dir("names");
    std::fs::write(dir.join("hello.txt"), b"x").unwrap();
    let mut reserved = HashSet::new();
    let p1 = super::proto::unique_path(&dir, "hello.txt", &reserved);
    assert_eq!(p1.file_name().unwrap(), "hello (1).txt");
    reserved.insert(p1.clone());
    let p2 = super::proto::unique_path(&dir, "hello.txt", &reserved);
    assert_eq!(p2.file_name().unwrap(), "hello (2).txt");

    // Multi-byte names are limited by UTF-8 byte length, not char count.
    let long_cn = format!("{}.txt", "汉".repeat(100));
    let sanitized = sanitize_file_name(&long_cn);
    assert!(sanitized.len() <= 180, "len={}", sanitized.len());
    assert!(sanitized.ends_with(".txt"));
    let long_no_ext = "汉".repeat(100);
    let sanitized2 = sanitize_file_name(&long_no_ext);
    assert!(sanitized2.len() <= 180, "len={}", sanitized2.len());
    assert!(std::str::from_utf8(sanitized2.as_bytes()).is_ok());

    let fp = super::proto::canonical_fingerprint(&"ab".repeat(32));
    assert_eq!(fp, "AB".repeat(32));
    let _ = std::fs::remove_dir_all(dir);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn protocol_register_and_full_transfer() {
    let root = temp_dir("e2e");
    let (receiver_state, receiver_id) = test_state(&root.join("receiver"), "Receiver", 0, 0);
    let (sender_state, sender_id) = test_state(&root.join("sender"), "Sender", 0, 0);

    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let receiver_addr = listener.local_addr().unwrap();
    let acceptor = tokio_rustls::TlsAcceptor::from(tls::server_config(&receiver_id).unwrap());
    let (_tx, rx) = tokio::sync::watch::channel(false);
    tokio::spawn(run_server(listener, acceptor, receiver_state.clone(), rx));

    // GET /info is compatible with local host checks.
    let info_resp = client::http_request(
        "127.0.0.1",
        receiver_addr.port(),
        "GET",
        "/api/localsend/v2/info",
        None,
        &sender_id,
        None,
    )
    .await
    .unwrap();
    assert_eq!(info_resp.status, 200);
    let info: DeviceInfo = serde_json::from_slice(&info_resp.body).unwrap();
    assert_eq!(info.alias, "Receiver");
    assert_eq!(info.port, 0); // /info responses follow the LocalSend public shape

    // POST /register discovers both sides (manual add fallback).
    client::manual_add_peer(
        sender_state.clone(),
        "127.0.0.1".to_string(),
        receiver_addr.port(),
    )
    .await;
    {
        let sender = sender_state.lock().unwrap();
        assert!(sender.peers.contains_key(&receiver_id.fingerprint));
    }
    {
        let receiver = receiver_state.lock().unwrap();
        assert!(receiver.peers.contains_key(&sender_id.fingerprint));
    }

    // Prepare-upload + upload with the receiver accepting.
    let source = root.join("payload.bin");
    let payload: Vec<u8> = (0..(3 * 1024 * 1024 + 123))
        .map(|i| (i % 251) as u8)
        .collect();
    std::fs::write(&source, &payload).unwrap();

    let peer = PeerEntry {
        info: info.clone(),
        address: "127.0.0.1".to_string(),
        port: receiver_addr.port(),
        protocol: "https".to_string(),
        last_seen_ms: super::now_ms(),
        manual: true,
    };

    let accept_state = receiver_state.clone();
    let accept_task = tokio::spawn(async move {
        let found = wait_for(
            || {
                {
                    accept_state
                        .lock()
                        .unwrap()
                        .pending
                        .as_ref()
                        .map(|p| p.request_id.clone())
                }
                .is_some()
            },
            Duration::from_secs(5),
        )
        .await;
        if found {
            let st = accept_state.lock().unwrap();
            let id = st.pending.as_ref().unwrap().request_id.clone();
            drop(st);
            let _ = respond_pending(&accept_state, &id, true);
        }
    });

    let file_id = super::new_id();
    let cancel = Arc::new(std::sync::atomic::AtomicBool::new(false));
    let transfer_id = {
        let mut st = sender_state.lock().unwrap();
        let mut entry = super::make_transfer(
            "send",
            "Receiver",
            &receiver_id.fingerprint,
            "payload.bin",
            payload.len() as u64,
            "waiting",
            None,
            None,
            None,
        );
        entry.cancel = cancel.clone();
        let id = entry.id.clone();
        super::add_transfer_entry(&mut st, entry);
        id
    };
    client::send_batch(
        sender_state.clone(),
        peer.clone(),
        super::new_id(),
        vec![SendFile {
            transfer_id: transfer_id.clone(),
            file_id,
            path: source.clone(),
            file_name: "payload.bin".to_string(),
            size: payload.len() as u64,
            mime: "application/octet-stream".to_string(),
            cancel,
        }],
    )
    .await;
    accept_task.await.unwrap();

    {
        let st = sender_state.lock().unwrap();
        let t = st.transfers.iter().find(|t| t.id == transfer_id).unwrap();
        assert_eq!(t.status, "completed", "error={:?}", t.error);
        assert_eq!(t.done, payload.len() as u64);
    }
    let saved = root.join("receiver").join("downloads").join("payload.bin");
    assert_eq!(std::fs::read(&saved).unwrap(), payload);
    {
        let st = receiver_state.lock().unwrap();
        let received = st
            .transfers
            .iter()
            .find(|t| t.direction == "receive" && t.status == "completed")
            .expect("receive transfer");
        assert_eq!(received.path, saved.to_string_lossy());
    }

    // Declined request returns 403 and marks the sender transfer failed.
    let decline_state = receiver_state.clone();
    let decline_task = tokio::spawn(async move {
        let found = wait_for(
            || {
                {
                    decline_state
                        .lock()
                        .unwrap()
                        .pending
                        .as_ref()
                        .map(|p| p.request_id.clone())
                }
                .is_some()
            },
            Duration::from_secs(5),
        )
        .await;
        if found {
            let st = decline_state.lock().unwrap();
            let id = st.pending.as_ref().unwrap().request_id.clone();
            drop(st);
            let _ = respond_pending(&decline_state, &id, false);
        }
    });
    let declined_fid = super::new_id();
    let declined_cancel = Arc::new(std::sync::atomic::AtomicBool::new(false));
    let declined_id = {
        let mut st = sender_state.lock().unwrap();
        let mut entry = super::make_transfer(
            "send",
            "Receiver",
            &receiver_id.fingerprint,
            "declined.bin",
            payload.len() as u64,
            "waiting",
            None,
            None,
            None,
        );
        entry.cancel = declined_cancel.clone();
        let id = entry.id.clone();
        super::add_transfer_entry(&mut st, entry);
        id
    };
    client::send_batch(
        sender_state.clone(),
        peer.clone(),
        super::new_id(),
        vec![SendFile {
            transfer_id: declined_id.clone(),
            file_id: declined_fid,
            path: source.clone(),
            file_name: "declined.bin".to_string(),
            size: payload.len() as u64,
            mime: "application/octet-stream".to_string(),
            cancel: declined_cancel,
        }],
    )
    .await;
    decline_task.await.unwrap();
    {
        let st = sender_state.lock().unwrap();
        let t = st.transfers.iter().find(|t| t.id == declined_id).unwrap();
        assert_eq!(t.status, "failed");
        assert_eq!(t.error.as_deref(), Some("declined"));
    }
    assert!(!root
        .join("receiver")
        .join("downloads")
        .join("declined.bin")
        .exists());

    let _ = std::fs::remove_dir_all(root);
}

#[test]
fn api_open_poll_close_releases_ports() {
    let root = temp_dir("api");
    let tcp_port = {
        let l = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        l.local_addr().unwrap().port()
    };
    let udp_port = {
        let s = std::net::UdpSocket::bind("0.0.0.0:0").unwrap();
        s.local_addr().unwrap().port()
    };
    let cfg = serde_json::json!({
        "alias": "Lifecycle",
        "dataDir": root.join("data").to_string_lossy(),
        "downloadDir": root.join("downloads").to_string_lossy(),
        "deviceType": "desktop",
        "port": tcp_port,
        "discoveryPort": udp_port,
    });
    let opened: serde_json::Value =
        serde_json::from_str(&super::api_open(&cfg.to_string())).unwrap();
    assert_eq!(opened["ok"], true, "{}", opened);
    let polled: serde_json::Value = serde_json::from_str(&super::api_poll()).unwrap();
    assert_eq!(polled["running"], true);
    assert_eq!(polled["port"], tcp_port);

    // Server is accepting TCP connections while the page/session is open.
    assert!(std::net::TcpStream::connect(("127.0.0.1", tcp_port)).is_ok());

    super::api_close();
    let polled: serde_json::Value = serde_json::from_str(&super::api_poll()).unwrap();
    assert_eq!(polled["running"], false);

    // After close both ports are released and no LocalSend service remains.
    let err = std::net::TcpStream::connect_timeout(
        &format!("127.0.0.1:{}", tcp_port).parse().unwrap(),
        Duration::from_millis(200),
    );
    assert!(err.is_err());
    match std::net::UdpSocket::bind(("127.0.0.1", udp_port)) {
        Ok(_) => {}
        Err(e) => panic!("udp port {} still bound: {}", udp_port, e),
    }

    let _ = std::fs::remove_dir_all(root);
}

#[derive(Debug)]
struct RequireAnyClient {
    provider: Arc<rustls::crypto::CryptoProvider>,
}

impl rustls::server::danger::ClientCertVerifier for RequireAnyClient {
    fn offer_client_auth(&self) -> bool {
        true
    }

    fn client_auth_mandatory(&self) -> bool {
        true
    }

    fn root_hint_subjects(&self) -> &[rustls::DistinguishedName] {
        &[]
    }

    fn verify_client_cert(
        &self,
        _end_entity: &rustls::pki_types::CertificateDer<'_>,
        _intermediates: &[rustls::pki_types::CertificateDer<'_>],
        _now: rustls::pki_types::UnixTime,
    ) -> Result<rustls::server::danger::ClientCertVerified, rustls::Error> {
        Ok(rustls::server::danger::ClientCertVerified::assertion())
    }

    fn verify_tls12_signature(
        &self,
        message: &[u8],
        cert: &rustls::pki_types::CertificateDer<'_>,
        dss: &rustls::DigitallySignedStruct,
    ) -> Result<rustls::client::danger::HandshakeSignatureValid, rustls::Error> {
        rustls::crypto::verify_tls12_signature(
            message,
            cert,
            dss,
            &self.provider.signature_verification_algorithms,
        )
    }

    fn verify_tls13_signature(
        &self,
        message: &[u8],
        cert: &rustls::pki_types::CertificateDer<'_>,
        dss: &rustls::DigitallySignedStruct,
    ) -> Result<rustls::client::danger::HandshakeSignatureValid, rustls::Error> {
        rustls::crypto::verify_tls13_signature(
            message,
            cert,
            dss,
            &self.provider.signature_verification_algorithms,
        )
    }

    fn supported_verify_schemes(&self) -> Vec<rustls::SignatureScheme> {
        self.provider
            .signature_verification_algorithms
            .supported_schemes()
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn client_presents_certificate_for_mtls_and_pins_server() {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};

    let root = temp_dir("mtls");
    let (client_state, client_id) = test_state(&root.join("client"), "Client", 53317, 53317);
    let (server_state, server_id) = test_state(&root.join("server"), "Server", 53317, 53317);

    #[allow(deprecated)]
    let provider = Arc::new(rustls::crypto::ring::default_provider());
    let cert = rustls::pki_types::CertificateDer::from(server_id.cert_der.clone());
    let key = rustls::pki_types::PrivateKeyDer::Pkcs8(rustls::pki_types::PrivatePkcs8KeyDer::from(
        server_id.key_pkcs8.clone(),
    ));
    let server_cfg = rustls::ServerConfig::builder_with_provider(provider.clone())
        .with_safe_default_protocol_versions()
        .unwrap()
        .with_client_cert_verifier(Arc::new(RequireAnyClient { provider }))
        .with_single_cert(vec![cert], key)
        .unwrap();
    let acceptor = tokio_rustls::TlsAcceptor::from(Arc::new(server_cfg));
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let server_fp = server_id.fingerprint.clone();
    let (fp_tx, fp_rx) = tokio::sync::oneshot::channel::<Option<String>>();
    let mut fp_tx = Some(fp_tx);
    let server_task = tokio::spawn(async move {
        for i in 0..2 {
            let Ok((tcp, _)) = listener.accept().await else {
                break;
            };
            let Ok(mut tls) = acceptor.accept(tcp).await else {
                continue;
            };
            if i == 0 {
                let client_fp = tls
                    .get_ref()
                    .1
                    .peer_certificates()
                    .and_then(|c| c.first())
                    .map(|c| tls::sha256_hex(c.as_ref()));
                if let Some(tx) = fp_tx.take() {
                    let _ = tx.send(client_fp);
                }
                let mut buf = [0u8; 4096];
                let _ = tls.read(&mut buf).await;
                let body = format!(
                    r#"{{"alias":"Server","version":"2.2","deviceModel":"Linux","deviceType":"desktop","fingerprint":"{}","download":false}}"#,
                    server_fp
                );
                let resp = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                    body.len(),
                    body
                );
                let _ = tls.write_all(resp.as_bytes()).await;
                let _ = tls.shutdown().await;
            } else {
                tokio::time::sleep(Duration::from_millis(200)).await;
            }
        }
    });

    // The request carries the client certificate and returns the server cert fp.
    let resp = client::http_request(
        "127.0.0.1",
        addr.port(),
        "POST",
        "/api/localsend/v2/register",
        Some(br#"{"alias":"Client"}"#),
        &client_id,
        None,
    )
    .await
    .unwrap();
    assert_eq!(resp.status, 200);
    assert_eq!(
        resp.peer_fingerprint.as_deref(),
        Some(server_id.fingerprint.as_str())
    );
    let seen_client_fp = fp_rx.await.unwrap();
    assert_eq!(
        seen_client_fp.as_deref(),
        Some(client_id.fingerprint.as_str())
    );

    // A mismatching pinned fingerprint rejects the handshake before sending.
    let bad = client::http_request(
        "127.0.0.1",
        addr.port(),
        "GET",
        "/api/localsend/v2/info",
        None,
        &client_id,
        Some(&"0".repeat(64)),
    )
    .await;
    assert!(bad.is_err());
    let _ = server_task.await;

    // Silence unused state warning while documenting the server state helper.
    assert_eq!(
        server_state.lock().unwrap().fingerprint,
        server_id.fingerprint
    );
    let _ = client_state;
    let _ = std::fs::remove_dir_all(root);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn upload_checksum_mismatch_is_rejected() {
    let root = temp_dir("hash");
    let (receiver_state, receiver_id) = test_state(&root.join("receiver"), "Receiver", 0, 0);
    let (sender_state, sender_id) = test_state(&root.join("sender"), "Sender", 0, 0);
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let acceptor = tokio_rustls::TlsAcceptor::from(tls::server_config(&receiver_id).unwrap());
    let (_tx, rx) = tokio::sync::watch::channel(false);
    tokio::spawn(run_server(listener, acceptor, receiver_state.clone(), rx));

    let payload = b"actual bytes";
    let wrong_sha = tls::sha256_hex(b"different bytes");
    let info = super::current_info(&sender_state, None);
    let prepare = serde_json::json!({
        "info": info,
        "files": {
            "file-1": {
                "id": "file-1",
                "fileName": "check.bin",
                "size": payload.len(),
                "fileType": "application/octet-stream",
                "sha256": wrong_sha,
            }
        }
    });

    let accept_state = receiver_state.clone();
    let accept_task = tokio::spawn(async move {
        let found = wait_for(
            || {
                {
                    accept_state
                        .lock()
                        .unwrap()
                        .pending
                        .as_ref()
                        .map(|p| p.request_id.clone())
                }
                .is_some()
            },
            Duration::from_secs(5),
        )
        .await;
        if found {
            let st = accept_state.lock().unwrap();
            let id = st.pending.as_ref().unwrap().request_id.clone();
            drop(st);
            let _ = respond_pending(&accept_state, &id, true);
        }
    });

    let prepare_body = serde_json::to_vec(&prepare).unwrap();
    let resp = client::http_request(
        "127.0.0.1",
        addr.port(),
        "POST",
        "/api/localsend/v2/prepare-upload",
        Some(&prepare_body),
        &sender_id,
        None,
    )
    .await
    .unwrap();
    accept_task.await.unwrap();
    assert_eq!(resp.status, 200, "{}", String::from_utf8_lossy(&resp.body));
    let parsed: super::proto::PrepareUploadResponse = serde_json::from_slice(&resp.body).unwrap();
    let token = parsed.files.get("file-1").unwrap();
    let upload_path = format!(
        "/api/localsend/v2/upload?sessionId={}&fileId=file-1&token={}",
        parsed.session_id, token
    );
    let upload = client::http_request(
        "127.0.0.1",
        addr.port(),
        "POST",
        &upload_path,
        Some(payload),
        &sender_id,
        None,
    )
    .await
    .unwrap();
    assert_eq!(
        upload.status,
        422,
        "{}",
        String::from_utf8_lossy(&upload.body)
    );
    assert!(!root
        .join("receiver")
        .join("downloads")
        .join("check.bin")
        .exists());
    let st = receiver_state.lock().unwrap();
    assert!(st.temp_files.is_empty());
    let t = st
        .transfers
        .iter()
        .find(|t| t.direction == "receive")
        .unwrap();
    assert_eq!(t.status, "failed");
    assert_eq!(t.error.as_deref(), Some("checksum mismatch"));
    drop(st);
    let _ = std::fs::remove_dir_all(root);
}
