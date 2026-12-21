#![cfg(target_os = "macos")]
mod support;
use aes_gcm::{
    AeadCore, Aes256Gcm, KeyInit,
    aead::{Aead, OsRng, Payload},
};
use base64::{Engine, engine::general_purpose::STANDARD};
use serde_json::json;
use sha2::{Digest, Sha256};
use std::{
    collections::HashSet,
    fs,
    io::{Read, Write},
    net::TcpStream,
    os::unix::fs::PermissionsExt,
    path::{Path, PathBuf},
    process::{Command, Stdio},
    time::Duration,
};
use support::{Client, Process, SERVER};
use wait_timeout::ChildExt;

fn fixture() -> PathBuf {
    let root = Path::new(env!("CARGO_MANIFEST_DIR"));
    let files = [
        "Database",
        "Store",
        "Catalog",
        "ExerciseIndex",
        "CompanionAPI",
        "CompanionSession",
    ]
    .map(|name| root.join(format!("../Move/{name}.swift")));
    let sources: Vec<_> = files
        .into_iter()
        .chain([root.join("fixture/main.swift")])
        .collect();
    let mut hash = Sha256::new();
    for source in &sources {
        hash.update(source.as_os_str().as_encoded_bytes());
        hash.update(Sha256::digest(fs::read(source).unwrap()));
    }
    for args in [
        &["swiftc", "-print-target-info"][..],
        &["--show-sdk-version"],
    ] {
        let info = Command::new("xcrun")
            .args(["--sdk", "macosx"])
            .args(args)
            .output()
            .unwrap();
        assert!(info.status.success());
        hash.update(info.stdout);
    }
    let cache = Path::new(SERVER).parent().unwrap().join("swift-fixtures");
    fs::create_dir_all(&cache).unwrap();
    let binary = cache.join(format!("{:x}", hash.finalize()));
    if !binary.is_file() {
        let temp = tempfile::tempdir_in(cache).unwrap();
        let output = temp.path().join("fixture");
        assert!(
            Command::new("xcrun")
                .args(["--sdk", "macosx", "swiftc"])
                .args(sources)
                .arg("-o")
                .arg(&output)
                .status()
                .unwrap()
                .success()
        );
        fs::rename(output, &binary).unwrap();
    }
    binary
}

fn pair(home: &Path, code: &str) -> bool {
    let mut child = Command::new("script")
        .args(["-q", "/dev/null", SERVER, "--pair"])
        .env("HOME", home)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    let mut reader = child.stdout.take().unwrap();
    let mut input = child.stdin.take().unwrap();
    let secret = code.to_owned();
    let worker = std::thread::spawn(move || {
        let mut prompt = [0; b"Paste the code from Move (hidden): ".len()];
        reader.read_exact(&mut prompt).unwrap();
        assert_eq!(&prompt, b"Paste the code from Move (hidden): ");
        std::thread::sleep(Duration::from_millis(25));
        writeln!(input, "{secret}").unwrap();
        let mut output = String::new();
        reader.read_to_string(&mut output).unwrap();
        assert!(!output.contains(&secret));
    });
    let status = child
        .wait_timeout(Duration::from_secs(15))
        .unwrap()
        .unwrap_or_else(|| {
            let _ = child.kill();
            let _ = child.wait();
            panic!("Pairing timed out")
        });
    worker.join().unwrap();
    status.success()
}

fn connect(address: &str) -> TcpStream {
    let socket = TcpStream::connect(address).unwrap();
    socket
        .set_read_timeout(Some(Duration::from_secs(5)))
        .unwrap();
    socket
}

fn handshake(address: &str) -> (TcpStream, [u8; 32]) {
    let mut peer = connect(address);
    let mut status = [0];
    peer.read_exact(&mut status).unwrap();
    assert_eq!(status, [0]);
    let mut challenge = [0; 32];
    peer.read_exact(&mut challenge).unwrap();
    (peer, challenge)
}

fn transport(code: &str) {
    let (address, key) = code.rsplit_once(':').unwrap();
    let cipher = Aes256Gcm::new_from_slice(&STANDARD.decode(key).unwrap()).unwrap();
    let (mut peer, challenge) = handshake(address);
    let nonce = Aes256Gcm::generate_nonce(&mut OsRng);
    let aad = [b"Move1 request".as_slice(), &challenge, &[0; 8]].concat();
    let ct = cipher
        .encrypt(
            &nonce,
            Payload {
                msg: br#"{"method":"list_routines"}"#,
                aad: &aad,
            },
        )
        .unwrap();
    let size = ((12 + ct.len()) as u32).to_be_bytes();
    let frame = [size.as_slice(), &nonce, &ct].concat();
    peer.write_all(&frame).unwrap();
    let mut header = [0; 4];
    peer.read_exact(&mut header).unwrap();
    let mut reply = vec![0; u32::from_be_bytes(header) as usize];
    peer.read_exact(&mut reply).unwrap();
    let aad = [
        b"Move1 response".as_slice(),
        &challenge,
        &[0; 8],
        &ct[ct.len() - 16..],
    ]
    .concat();
    let body = cipher
        .decrypt(
            (&reply[..12]).into(),
            Payload {
                msg: &reply[12..],
                aad: &aad,
            },
        )
        .unwrap();
    assert!(serde_json::from_slice::<serde_json::Value>(&body).unwrap()["routines"].is_array());
    peer.write_all(&frame).unwrap();
    assert_eq!(peer.read(&mut header).unwrap(), 0);
    let (mut fresh, other) = handshake(address);
    assert_ne!(other, challenge);
    fresh.write_all(&frame).unwrap();
    assert_eq!(fresh.read(&mut header).unwrap(), 0);
    let held: Vec<_> = (0..8).map(|_| handshake(address)).collect();
    let mut busy = connect(address);
    let mut bytes = vec![];
    busy.read_to_end(&mut bytes).unwrap();
    assert_eq!(bytes, [1]);
    drop(held);
}

#[test]
fn live_journal() {
    let temp = tempfile::tempdir().unwrap();
    let home = temp.path();
    let server = Process::start(Command::new(fixture()).arg(home.join("journal")));
    let code = server.line();
    transport(&code);
    assert!(pair(home, &code));
    let session = home.join(".move/session");
    assert_eq!(
        session.metadata().unwrap().permissions().mode() & 0o777,
        0o600
    );
    let wrong = format!(
        "{}:{}",
        code.rsplit_once(':').unwrap().0,
        STANDARD.encode([0; 32])
    );
    assert!(!pair(home, &wrong));
    assert!(fs::read_to_string(&session).unwrap() == code);
    let mut client = Client::start(home, &["--live"], 16);
    let catalog = client.call("search_catalog", json!({"query":"rdl"}));
    assert_eq!(catalog["exercises"][0], "Romanian Deadlift");
    let page = client.call("search_catalog", json!({}));
    assert_eq!(page["exercises"].as_array().unwrap().len(), 25);
    assert_ne!(page, client.call("search_catalog", json!({"offset":25})));
    for tool in ["search_catalog", "search_exercises"] {
        client.rejects(tool, json!({"offset":-1}));
    }
    let totals = json!({"exercises":1,"sets":1});
    assert_eq!(client.call("training_totals", json!({})), totals);
    assert_eq!(
        client.call("search_exercises", json!({"query":"squ"}))["exercises"][0]["exercise"],
        "Squat"
    );
    assert_eq!(
        client.call("search_exercises", json!({"after":"Squat"}))["exercises"],
        json!([])
    );
    let page = client.call("list_workouts", json!({"query":"Squat"}));
    let first = &page["workouts"][0];
    assert_eq!(first["sets"], 1);
    assert_eq!(
        client.call("list_workouts", json!({"after":first["id"]}))["workouts"],
        json!([])
    );
    let mut args = json!({"name":"Test","exercises":[{"name":"rdl","kg":62.5,"reps":8,"maxReps":12,"sets":3}]});
    let routine = client.call("create_routine", args.clone());
    client.rejects("create_routine", args.clone());
    args["name"] = json!("Bad");
    args["exercises"][0]["maxReps"] = json!(7);
    client.rejects("create_routine", args);
    assert_eq!(
        client.call("list_routines", json!({}))["routines"]
            .as_array()
            .unwrap()
            .last(),
        Some(&routine)
    );
    let id = &routine["id"];
    let details = client.call("get_workout", json!({"id":id}));
    let exercise = &details["exercises"][0];
    assert_eq!(exercise["name"], "Romanian Deadlift");
    let sets = exercise["sets"].as_array().unwrap();
    assert_eq!(sets.len(), 3);
    assert!(
        sets.iter()
            .all(|s| s["weight"] == 62.5 && s["target"] == json!({"lower":8,"upper":12}))
    );
    client.call("update_routine", json!({"id":id,"name":"Renamed"}));
    assert_eq!(
        client.call("get_workout", json!({"id":id}))["name"],
        "Renamed"
    );
    client.call(
        "update_plan",
        json!({"schedule":{"2":id},"goal":5,"unit":"kg","rest":45}),
    );
    let plan = client.call("get_plan", json!({}));
    assert_eq!(plan["schedule"], json!({"2":id}));
    assert_eq!(plan["goal"], 5);
    assert_eq!(plan["rest"], 45);
    client.call("delete_routine", json!({"id":id}));
    assert_eq!(client.call("get_plan", json!({}))["schedule"], json!({}));
    client.rejects("delete_routine", json!({"id":id}));
    let workout=client.call("create_workout",json!({"name":"Legs","started":"2025-01-01T10:00:00-06:00","ended":"2025-01-01T11:00:00-06:00","exercises":[{"name":"Squat","entries":[{"kg":20,"reps":10},{"kg":60,"reps":8,"sets":2}]}]}));
    let id = &workout["id"];
    assert_eq!(
        client.call("latest_workout", json!({"query":"Legs"}))["id"],
        *id
    );
    assert_eq!(
        client.call("exercise_progress", json!({"name":"Squat","metric":"kg"}))["points"][0]["value"],
        60
    );
    let mut requests: HashSet<_> = (0..12)
        .map(|_| {
            client.send(
                "tools/call",
                json!({"name":"training_totals","arguments":{}}),
            )
        })
        .collect();
    for _ in 0..12 {
        let (key, result) = client.receive();
        assert!(requests.remove(&key));
        assert_eq!(result["structuredContent"]["sets"], 4);
    }
    client.rejects(
        "update_workout",
        json!({"id":id,"ended":"2024-01-01T00:00:00Z"}),
    );
    let saved = client.call("get_workout", json!({"id":id}));
    let weights: Vec<_> = saved["exercises"][0]["sets"]
        .as_array()
        .unwrap()
        .iter()
        .map(|s| s["weight"].as_u64().unwrap())
        .collect();
    assert_eq!(weights, [20, 60, 60]);
    client.call(
        "update_workout",
        json!({"id":id,"name":"Push","exercises":[{"name":"Bench","kg":10,"reps":8}]}),
    );
    assert_eq!(client.call("training_totals", json!({}))["sets"], 2);
    assert_eq!(
        client.call("list_workouts", json!({"query":"Push"}))["workouts"][0]["id"],
        *id
    );
    client.call("delete_workout", json!({"id":id}));
    assert_eq!(client.call("training_totals", json!({})), totals);
    client.rejects("get_workout", json!({"id":id}));
    client.rejects("list_routines", json!({"method":"delete_workout"}));
    fs::remove_file(session).unwrap();
    for name in ["list_routines", "search_catalog"] {
        client.rejects(name, json!({}));
    }
}
