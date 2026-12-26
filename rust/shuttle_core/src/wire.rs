use std::io;

use serde::Serialize;
use tokio::io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt};

use crate::protocol::MAX_FRAME;

pub async fn write_frame<W: AsyncWrite + Unpin>(
    w: &mut W,
    kind: u8,
    payload: &[u8],
) -> io::Result<()> {
    if payload.len() > MAX_FRAME as usize {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "frame too large",
        ));
    }
    let len = payload.len() as u32;
    let mut head = [0u8; 5];
    head[0] = kind;
    head[1..5].copy_from_slice(&len.to_be_bytes());
    w.write_all(&head).await?;
    if !payload.is_empty() {
        w.write_all(payload).await?;
    }
    w.flush().await
}

pub async fn write_json<W, T>(w: &mut W, kind: u8, val: &T) -> io::Result<()>
where
    W: AsyncWrite + Unpin,
    T: Serialize,
{
    let payload = serde_json::to_vec(val)?;
    write_frame(w, kind, &payload).await
}

pub async fn read_frame_header<R: AsyncRead + Unpin>(r: &mut R) -> io::Result<(u8, u32)> {
    let mut head = [0u8; 5];
    r.read_exact(&mut head).await?;
    let kind = head[0];
    let len = u32::from_be_bytes([head[1], head[2], head[3], head[4]]);
    Ok((kind, len))
}

pub async fn read_frame_payload<R: AsyncRead + Unpin>(
    r: &mut R,
    len: u32,
) -> io::Result<Vec<u8>> {
    if len > MAX_FRAME {
        return Err(io::Error::new(io::ErrorKind::InvalidData, "frame too large"));
    }
    let mut buf = vec![0u8; len as usize];
    r.read_exact(&mut buf).await?;
    Ok(buf)
}

pub async fn read_frame_limited<R: AsyncRead + Unpin>(
    r: &mut R,
    max_len: usize,
) -> io::Result<(u8, Vec<u8>)> {
    let (kind, len) = read_frame_header(r).await?;
    if len as usize > max_len || len > MAX_FRAME {
        return Err(io::Error::new(io::ErrorKind::InvalidData, "frame too large"));
    }
    let mut buf = vec![0u8; len as usize];
    r.read_exact(&mut buf).await?;
    Ok((kind, buf))
}

#[allow(dead_code)]
pub async fn read_frame<R: AsyncRead + Unpin>(r: &mut R) -> io::Result<(u8, Vec<u8>)> {
    read_frame_limited(r, MAX_FRAME as usize).await
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn limited_reader_rejects_oversized_frame_without_allocating_body() {
        let (mut client, mut server) = tokio::io::duplex(64);
        let mut head = [0u8; 5];
        head[0] = 7;
        head[1..5].copy_from_slice(&1024u32.to_be_bytes());
        tokio::io::AsyncWriteExt::write_all(&mut client, &head)
            .await
            .unwrap();
        let err = read_frame_limited(&mut server, 16).await.unwrap_err();
        assert_eq!(err.kind(), io::ErrorKind::InvalidData);
    }

    #[tokio::test]
    async fn limited_reader_reads_within_budget() {
        let (mut client, mut server) = tokio::io::duplex(64);
        write_frame(&mut client, 3, b"hello").await.unwrap();
        let (kind, payload) = read_frame_limited(&mut server, 16).await.unwrap();
        assert_eq!(kind, 3);
        assert_eq!(payload, b"hello");
    }
}
