use serde_json::{Value, json};
use std::{
    io::{BufRead, BufReader, Write},
    path::Path,
    process::{Child, Command, Stdio},
    sync::mpsc::{self, Receiver},
    time::Duration,
};

pub const SERVER: &str = env!("CARGO_BIN_EXE_move-mcp");

pub struct Process {
    pub child: Child,
    lines: Receiver<String>,
}

impl Process {
    pub fn start(cmd: &mut Command) -> Self {
        let mut child = cmd
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .spawn()
            .unwrap();
        let output = child.stdout.take().unwrap();
        let (tx, lines) = mpsc::channel();
        std::thread::spawn(move || {
            for line in BufReader::new(output).lines().map_while(Result::ok) {
                if tx.send(line).is_err() {
                    break;
                }
            }
        });
        Self { child, lines }
    }
    pub fn line(&self) -> String {
        self.lines
            .recv_timeout(Duration::from_secs(15))
            .expect("Missing process response")
    }
}

impl Drop for Process {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

pub struct Client {
    process: Process,
    id: u64,
}

impl Client {
    pub fn start(home: &Path, args: &[&str], count: usize) -> Self {
        let process = Process::start(Command::new(SERVER).env("HOME", home).args(args));
        let mut client = Self { process, id: 0 };
        let info=client.request("initialize",json!({"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"move-interop","version":"1"}}));
        assert!(info["capabilities"]["tools"].is_object());
        assert_eq!(info["protocolVersion"], "2025-06-18");
        client.write(json!({"jsonrpc":"2.0","method":"notifications/initialized"}));
        let list = client.request("tools/list", json!({}));
        let tools = list["tools"].as_array().unwrap();
        assert_eq!(tools.len(), count);
        for tool in tools {
            assert_eq!(tool["inputSchema"]["type"], "object");
            assert!(tool["annotations"]["readOnlyHint"].is_boolean());
        }
        client
    }
    fn write(&mut self, message: Value) {
        writeln!(self.process.child.stdin.as_mut().unwrap(), "{message}").unwrap();
    }
    pub fn send(&mut self, method: &str, params: Value) -> u64 {
        self.id += 1;
        self.write(json!({"jsonrpc":"2.0","method":method,"params":params,"id":self.id}));
        self.id
    }
    pub fn receive(&self) -> (u64, Value) {
        let reply: Value = serde_json::from_str(&self.process.line()).unwrap();
        assert_eq!(reply["jsonrpc"], "2.0");
        assert!(reply["result"].is_object(), "{reply}");
        (reply["id"].as_u64().unwrap(), reply["result"].clone())
    }
    fn request(&mut self, method: &str, params: Value) -> Value {
        let expected = self.send(method, params);
        let (id, result) = self.receive();
        assert_eq!(id, expected);
        result
    }
    fn tool(&mut self, name: &str, args: Value) -> Value {
        self.request("tools/call", json!({"name":name,"arguments":args}))
    }
    pub fn call(&mut self, name: &str, args: Value) -> Value {
        let result = self.tool(name, args);
        assert_eq!(result["isError"], false, "{name}: {result}");
        let text: Value =
            serde_json::from_str(result["content"][0]["text"].as_str().unwrap()).unwrap();
        assert_eq!(text, result["structuredContent"]);
        text
    }
    pub fn rejects(&mut self, name: &str, args: Value) {
        let result = self.tool(name, args);
        assert_eq!(result["isError"], true, "{name}: {result}");
    }
}
