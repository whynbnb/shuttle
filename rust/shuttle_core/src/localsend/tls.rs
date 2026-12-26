use std::fs;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::{SystemTime, UNIX_EPOCH};

use ring::rand::{SecureRandom, SystemRandom};
use ring::signature::{EcdsaKeyPair, KeyPair, ECDSA_P256_SHA256_ASN1_SIGNING};
use rustls::client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier};
use rustls::pki_types::{CertificateDer, PrivateKeyDer, PrivatePkcs8KeyDer, ServerName, UnixTime};
use rustls::{
    ClientConfig, DigitallySignedStruct, Error as TlsError, ServerConfig, SignatureScheme,
};

pub struct Identity {
    pub cert_der: Vec<u8>,
    pub key_pkcs8: Vec<u8>,
    pub fingerprint: String,
}

pub fn sha256_hex(data: &[u8]) -> String {
    let digest = ring::digest::digest(&ring::digest::SHA256, data);
    let mut out = String::with_capacity(64);
    for b in digest.as_ref() {
        out.push_str(&format!("{:02X}", b));
    }
    out
}

// ---------------------------------------------------------------------------
// Minimal DER encoding to build a self-signed ECDSA P-256 X.509 certificate.
// LocalSend uses self-signed HTTPS certificates on port 53317.
// ---------------------------------------------------------------------------

fn der_len(n: usize) -> Vec<u8> {
    if n < 0x80 {
        vec![n as u8]
    } else {
        let mut bytes = Vec::new();
        let mut v = n;
        while v > 0 {
            bytes.push((v & 0xff) as u8);
            v >>= 8;
        }
        bytes.reverse();
        let mut out = Vec::with_capacity(bytes.len() + 1);
        out.push(0x80 | bytes.len() as u8);
        out.extend_from_slice(&bytes);
        out
    }
}

fn tlv(tag: u8, content: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(content.len() + 6);
    out.push(tag);
    out.extend_from_slice(&der_len(content.len()));
    out.extend_from_slice(content);
    out
}

fn seq(parts: &[Vec<u8>]) -> Vec<u8> {
    let mut content = Vec::new();
    for p in parts {
        content.extend_from_slice(p);
    }
    tlv(0x30, &content)
}

fn set(parts: &[Vec<u8>]) -> Vec<u8> {
    let mut content = Vec::new();
    for p in parts {
        content.extend_from_slice(p);
    }
    tlv(0x31, &content)
}

fn integer(bytes: &[u8]) -> Vec<u8> {
    let mut start = 0;
    while start + 1 < bytes.len() && bytes[start] == 0 {
        start += 1;
    }
    let mut content = bytes[start..].to_vec();
    if content.is_empty() {
        content.push(0);
    }
    if content[0] & 0x80 != 0 {
        content.insert(0, 0);
    }
    tlv(0x02, &content)
}

fn oid(bytes: &[u8]) -> Vec<u8> {
    tlv(0x06, bytes)
}

fn utf8_string(value: &str) -> Vec<u8> {
    tlv(0x0c, value.as_bytes())
}

fn utc_time(secs: i64) -> Vec<u8> {
    let days = secs.div_euclid(86400);
    let rem = secs.rem_euclid(86400);
    let (y, m, d) = civil_from_days(days);
    let hh = rem / 3600;
    let mm = (rem % 3600) / 60;
    let ss = rem % 60;
    let text = if (1950..=2049).contains(&y) {
        format!("{:02}{:02}{:02}{:02}{:02}{:02}Z", y % 100, m, d, hh, mm, ss)
    } else {
        return tlv(
            0x18,
            format!("{:04}{:02}{:02}{:02}{:02}{:02}Z", y, m, d, hh, mm, ss).as_bytes(),
        );
    };
    tlv(0x17, text.as_bytes())
}

fn civil_from_days(z: i64) -> (i64, i64, i64) {
    let z = z + 719468;
    let era = if z >= 0 { z } else { z - 146096 } / 146097;
    let doe = z - era * 146097;
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    let y = yoe + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    let y = if m <= 2 { y + 1 } else { y };
    (y, m, d)
}

fn extension(oid_bytes: &[u8], critical: bool, value_der: &[u8]) -> Vec<u8> {
    let mut parts = vec![oid(oid_bytes)];
    if critical {
        parts.push(tlv(0x01, &[0xff]));
    }
    parts.push(tlv(0x04, value_der));
    seq(&parts)
}

fn name(common_name: &str, organization: &str) -> Vec<u8> {
    let cn = seq(&[oid(&[0x55, 0x04, 0x03]), utf8_string(common_name)]);
    let org = seq(&[oid(&[0x55, 0x04, 0x0a]), utf8_string(organization)]);
    seq(&[set(&[cn]), set(&[org])])
}

fn generate_identity() -> Result<Identity, String> {
    let rng = SystemRandom::new();
    let pkcs8 = EcdsaKeyPair::generate_pkcs8(&ECDSA_P256_SHA256_ASN1_SIGNING, &rng)
        .map_err(|_| "failed to generate TLS key".to_string())?;
    let key_pair = EcdsaKeyPair::from_pkcs8(&ECDSA_P256_SHA256_ASN1_SIGNING, pkcs8.as_ref(), &rng)
        .map_err(|_| "failed to load generated TLS key".to_string())?;
    let public_key = key_pair.public_key().as_ref().to_vec();

    let mut serial = [0u8; 16];
    rng.fill(&mut serial)
        .map_err(|_| "failed to generate serial".to_string())?;
    serial[0] &= 0x7f;
    if serial.iter().all(|b| *b == 0) {
        serial[15] = 1;
    }

    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0);
    let validity = seq(&[utc_time(now - 86400), utc_time(now + 3650 * 86400)]);

    // AlgorithmIdentifier: ecdsa-with-SHA256
    let sig_alg = seq(&[oid(&[0x2a, 0x86, 0x48, 0xce, 0x3d, 0x04, 0x03, 0x02])]);
    // SubjectPublicKeyInfo: id-ecPublicKey + prime256v1
    let spki = seq(&[
        seq(&[
            oid(&[0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01]),
            oid(&[0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07]),
        ]),
        tlv(0x03, &[&[0x00u8][..], &public_key[..]].concat()),
    ]);

    let subject_name = name("Shuttle LocalSend", "Shuttle");

    // Extensions: basicConstraints(CA=false), keyUsage(digitalSignature),
    // extendedKeyUsage(serverAuth), subjectAltName(DNS + IPv4 loopback).
    let exts = seq(&[
        extension(&[0x55, 0x1d, 0x13], true, &seq(&[])),
        extension(&[0x55, 0x1d, 0x0f], true, &tlv(0x03, &[0x00, 0x80])),
        extension(
            &[0x55, 0x1d, 0x25],
            false,
            &seq(&[oid(&[0x2b, 0x06, 0x01, 0x05, 0x05, 0x07, 0x03, 0x01])]),
        ),
        extension(
            &[0x55, 0x1d, 0x11],
            false,
            &seq(&[tlv(0x82, b"shuttle.local"), tlv(0x87, &[127, 0, 0, 1])]),
        ),
    ]);

    let tbs = seq(&[
        tlv(0xa0, &integer(&[2])),
        integer(&serial),
        sig_alg.clone(),
        subject_name.clone(),
        validity,
        subject_name,
        spki,
        tlv(0xa3, &exts),
    ]);

    let signature = key_pair
        .sign(&rng, &tbs)
        .map_err(|_| "failed to sign TLS certificate".to_string())?;
    let cert_der = seq(&[
        tbs,
        sig_alg,
        tlv(0x03, &[&[0x00u8][..], signature.as_ref()].concat()),
    ]);
    let fingerprint = sha256_hex(&cert_der);

    Ok(Identity {
        cert_der,
        key_pkcs8: pkcs8.as_ref().to_vec(),
        fingerprint,
    })
}

fn identity_dir(data_dir: &str) -> PathBuf {
    Path::new(data_dir).join("localsend_compat")
}

/// Load the persistent self-signed identity from `data_dir`, creating it on
/// first use. The identity lives in its own isolated subdirectory.
pub fn load_or_create_identity(data_dir: &str) -> Result<Identity, String> {
    let dir = identity_dir(data_dir);
    fs::create_dir_all(&dir).map_err(|e| format!("cannot create identity directory: {}", e))?;
    let cert_path = dir.join("cert.der");
    let key_path = dir.join("key.pk8");
    if let (Ok(cert_der), Ok(key_pkcs8)) = (fs::read(&cert_path), fs::read(&key_path)) {
        if !cert_der.is_empty() && !key_pkcs8.is_empty() {
            let fingerprint = sha256_hex(&cert_der);
            if server_config(&Identity {
                cert_der: cert_der.clone(),
                key_pkcs8: key_pkcs8.clone(),
                fingerprint: fingerprint.clone(),
            })
            .is_ok()
            {
                return Ok(Identity {
                    cert_der,
                    key_pkcs8,
                    fingerprint,
                });
            }
        }
    }

    let identity = generate_identity()?;
    fs::write(&cert_path, &identity.cert_der)
        .map_err(|e| format!("cannot save certificate: {}", e))?;
    fs::write(&key_path, &identity.key_pkcs8)
        .map_err(|e| format!("cannot save private key: {}", e))?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = fs::set_permissions(&key_path, fs::Permissions::from_mode(0o600));
    }
    Ok(identity)
}

#[allow(deprecated)]
fn provider() -> Arc<rustls::crypto::CryptoProvider> {
    Arc::new(rustls::crypto::ring::default_provider())
}

pub fn server_config(identity: &Identity) -> Result<Arc<ServerConfig>, String> {
    let cert = CertificateDer::from(identity.cert_der.clone());
    let key = PrivateKeyDer::Pkcs8(PrivatePkcs8KeyDer::from(identity.key_pkcs8.clone()));
    let cfg = ServerConfig::builder_with_provider(provider())
        .with_safe_default_protocol_versions()
        .map_err(|e| format!("TLS config error: {}", e))?
        .with_no_client_auth()
        .with_single_cert(vec![cert], key)
        .map_err(|e| format!("TLS certificate error: {}", e))?;
    Ok(Arc::new(cfg))
}

/// Builds the TLS client config used for LocalSend peers. It presents this
/// device's certificate as a client certificate (required by LocalSend's mTLS
/// servers) and optionally pins the peer to an expected certificate
/// fingerprint (uppercase/lowercase SHA-256 of the DER certificate).
pub fn client_config(
    identity: &Identity,
    expected_fingerprint: Option<&str>,
) -> Result<Arc<ClientConfig>, String> {
    let prov = provider();
    let expected = expected_fingerprint
        .map(|s| s.trim())
        .filter(|s| s.len() == 64 && s.chars().all(|c| c.is_ascii_hexdigit()))
        .map(|s| s.to_ascii_uppercase());
    let verifier = Arc::new(AcceptAnyCert {
        provider: prov.clone(),
        expected,
    });
    let cert = CertificateDer::from(identity.cert_der.clone());
    let key = PrivateKeyDer::Pkcs8(PrivatePkcs8KeyDer::from(identity.key_pkcs8.clone()));
    let mut cfg = ClientConfig::builder_with_provider(prov)
        .with_safe_default_protocol_versions()
        .map_err(|e| format!("TLS config error: {}", e))?
        .dangerous()
        .with_custom_certificate_verifier(verifier)
        .with_client_auth_cert(vec![cert], key)
        .map_err(|e| format!("TLS client certificate error: {}", e))?;
    cfg.alpn_protocols = vec![b"http/1.1".to_vec()];
    Ok(Arc::new(cfg))
}

/// LocalSend peers use self-signed certificates and authenticate at the UI
/// level via the advertised fingerprint, so the basic compatibility client
/// accepts the peer's certificate without a CA chain check.
#[derive(Debug)]
struct AcceptAnyCert {
    provider: Arc<rustls::crypto::CryptoProvider>,
    expected: Option<String>,
}

impl ServerCertVerifier for AcceptAnyCert {
    fn verify_server_cert(
        &self,
        end_entity: &CertificateDer<'_>,
        _intermediates: &[CertificateDer<'_>],
        _server_name: &ServerName<'_>,
        _ocsp_response: &[u8],
        _now: UnixTime,
    ) -> Result<ServerCertVerified, TlsError> {
        if let Some(expected) = &self.expected {
            let actual = sha256_hex(end_entity.as_ref());
            if !actual.eq_ignore_ascii_case(expected) {
                return Err(TlsError::General(format!(
                    "peer certificate fingerprint mismatch: expected {}, got {}",
                    expected, actual
                )));
            }
        }
        Ok(ServerCertVerified::assertion())
    }

    fn verify_tls12_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, TlsError> {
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
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, TlsError> {
        rustls::crypto::verify_tls13_signature(
            message,
            cert,
            dss,
            &self.provider.signature_verification_algorithms,
        )
    }

    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        self.provider
            .signature_verification_algorithms
            .supported_schemes()
    }
}
