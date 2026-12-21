use aes_gcm::{
    AeadCore, Aes256Gcm, KeyInit,
    aead::{Aead, OsRng, Payload},
};
use anyhow::{Context, Result, bail, ensure};
use base64::{Engine, engine::general_purpose::STANDARD};
use serde_json::{Value, json};
use std::{
    fs,
    io::{Read, Write},
    net::{SocketAddrV4, TcpStream},
    path::PathBuf,
    sync::Mutex,
    time::{Duration, Instant},
};

fn session_path() -> Result<PathBuf> {
    Ok(std::env::home_dir()
        .context("Missing home directory")?
        .join(".move/session"))
}

pub fn pair() -> Result<()> {
    let code = rpassword::prompt_password("Paste the code from Move (hidden): ")?;
    save_pairing(code.trim(), &session_path()?)?;
    eprintln!("Connected to Move. Keep the MCP Companion screen open.");
    Ok(())
}

fn save_pairing(code: &str, path: &std::path::Path) -> Result<()> {
    let mut connection = Connection::open(code, Instant::now() + Duration::from_secs(8))?;
    let reply = connection.exchange(
        br#"{"method":"list_routines"}"#,
        Instant::now() + Duration::from_secs(8),
    )?;
    ensure!(reply["routines"].is_array(), "Unable to read Move routines");
    let parent = path.parent().unwrap();
    fs::create_dir_all(parent)?;
    let mut file = tempfile::NamedTempFile::new_in(parent)?;
    file.write_all(code.as_bytes())?;
    file.persist(path)?;
    Ok(())
}

#[derive(Default)]
pub struct Pool(Mutex<Vec<Connection>>);

impl Pool {
    pub fn call(&self, method: &str, mut args: Value, read: bool) -> Result<Value> {
        if method == "search_exercises"
            && let Some(cursor) = args.as_object_mut().unwrap().remove("after")
        {
            args["afterName"] = cursor;
        }
        args["method"] = json!(method);
        let data = serde_json::to_vec(&args)?;
        ensure!(data.len() + 28 <= 65536, "Request exceeds 64 KiB");
        let code =
            fs::read_to_string(session_path()?).context("Start sharing and run move-mcp --pair")?;
        self.send(&code, &data, read)
    }

    fn send(&self, code: &str, data: &[u8], read: bool) -> Result<Value> {
        let deadline = Instant::now() + Duration::from_secs(8);
        let cached = {
            let mut pool = self.0.lock().unwrap();
            pool.retain(|c| {
                c.code == code && c.last.elapsed() < Duration::from_secs(40) && c.seq < 1_000_000
            });
            pool.pop()
        };
        let reused = cached.is_some();
        let mut conn = match cached {
            Some(c) => c,
            None => Connection::open(code, deadline)?,
        };
        let mut result = conn.exchange(data, deadline);
        if reused && read && result.is_err() && Instant::now() < deadline {
            conn = Connection::open(code, deadline)?;
            result = conn.exchange(data, deadline);
        }
        let reply = result.context(if read {
            "Cannot verify Move. Check Wi-Fi and pairing."
        } else {
            "Write outcome unknown. Check Move before retrying."
        })?;
        self.0.lock().unwrap().push(conn);
        if let Some(error) = reply["error"].as_str() {
            bail!("{error}")
        }
        Ok(reply)
    }
}

struct Connection {
    code: String,
    socket: TcpStream,
    cipher: Aes256Gcm,
    challenge: [u8; 32],
    seq: u64,
    last: Instant,
}

fn remaining(deadline: Instant) -> Result<Duration> {
    deadline
        .checked_duration_since(Instant::now())
        .context("Move timed out")
}

fn receive(mut socket: &TcpStream, mut buffer: &mut [u8], deadline: Instant) -> Result<()> {
    while !buffer.is_empty() {
        socket.set_read_timeout(Some(remaining(deadline)?))?;
        let count = socket.read(buffer)?;
        ensure!(count > 0, "Disconnected");
        buffer = &mut buffer[count..];
    }
    Ok(())
}

impl Connection {
    fn open(code: &str, deadline: Instant) -> Result<Self> {
        let (address, secret) = code.rsplit_once(':').context("Invalid pairing code")?;
        let address: SocketAddrV4 = address.parse()?;
        ensure!(address.port() != 0, "Invalid port");
        let key = STANDARD
            .decode(secret)
            .map_err(|_| anyhow::anyhow!("Invalid pairing code"))?;
        let cipher =
            Aes256Gcm::new_from_slice(&key).map_err(|_| anyhow::anyhow!("Invalid pairing code"))?;
        for attempt in 0..3 {
            let socket = TcpStream::connect_timeout(
                &address.into(),
                remaining(deadline)?.min(Duration::from_secs(3)),
            )?;
            socket.set_nodelay(true)?;
            let mut status = [0];
            receive(&socket, &mut status, deadline)?;
            if status[0] == 1 {
                std::thread::sleep(Duration::from_millis(50 << attempt));
                continue;
            }
            ensure!(status[0] == 0, "Unexpected handshake");
            let mut challenge = [0; 32];
            receive(&socket, &mut challenge, deadline)?;
            return Ok(Self {
                code: code.into(),
                socket,
                cipher,
                challenge,
                seq: 0,
                last: Instant::now(),
            });
        }
        bail!("Move is busy. Try again.")
    }

    fn exchange(&mut self, data: &[u8], deadline: Instant) -> Result<Value> {
        let seq = self.seq.to_be_bytes();
        let nonce = Aes256Gcm::generate_nonce(&mut OsRng);
        let aad = [b"Move1 request".as_slice(), &self.challenge, &seq].concat();
        let encrypted = self
            .cipher
            .encrypt(
                &nonce,
                Payload {
                    msg: data,
                    aad: &aad,
                },
            )
            .map_err(|_| anyhow::anyhow!("Encryption failed"))?;
        let size = ((encrypted.len() + 12) as u32).to_be_bytes();
        let frame = [size.as_slice(), &nonce, &encrypted].concat();
        self.socket.set_write_timeout(Some(remaining(deadline)?))?;
        self.socket.write_all(&frame)?;
        let mut header = [0; 4];
        receive(&self.socket, &mut header, deadline)?;
        let length = u32::from_be_bytes(header) as usize;
        ensure!((28..=2_000_028).contains(&length), "Invalid reply size");
        let mut reply = vec![0; length];
        receive(&self.socket, &mut reply, deadline)?;
        let aad = [
            b"Move1 response".as_slice(),
            &self.challenge,
            &seq,
            &encrypted[encrypted.len() - 16..],
        ]
        .concat();
        let bytes = self
            .cipher
            .decrypt(
                (&reply[..12]).into(),
                Payload {
                    msg: &reply[12..],
                    aad: &aad,
                },
            )
            .map_err(|_| anyhow::anyhow!("Invalid reply"))?;
        self.seq += 1;
        self.last = Instant::now();
        Ok(serde_json::from_slice(&bytes)?)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejected_pairing_preserves_session() {
        let home = tempfile::tempdir().unwrap();
        let path = home.path().join("session");
        fs::write(&path, "original").unwrap();
        assert!(save_pairing("invalid", &path).is_err());
        assert_eq!(fs::read_to_string(path).unwrap(), "original");
    }

    #[test]
    fn disconnected_write_is_never_replayed() {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let code = format!(
            "{}:{}",
            listener.local_addr().unwrap(),
            STANDARD.encode([1; 32])
        );
        let server = std::thread::spawn(move || {
            let (mut peer, _) = listener.accept().unwrap();
            peer.write_all(&[0; 33]).unwrap();
            let mut header = [0; 4];
            peer.read_exact(&mut header).unwrap();
            peer.read_exact(&mut vec![0; u32::from_be_bytes(header) as usize])
                .unwrap();
            drop(peer);
            listener.set_nonblocking(true).unwrap();
            listener
        });
        let pool = Pool::default();
        let result = pool.send(&code, b"{}", false);
        assert!(result.unwrap_err().to_string().contains("outcome unknown"));
        assert_eq!(
            server.join().unwrap().accept().unwrap_err().kind(),
            std::io::ErrorKind::WouldBlock
        );
    }
}
