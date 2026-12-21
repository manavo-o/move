mod live;
mod snapshot;
mod tools;

use anyhow::{Result, bail};
use rmcp::{
    ServerHandler, ServiceExt,
    model::*,
    service::{RequestContext, RoleServer},
};
use serde_json::Value;
use std::sync::Arc;
use tokio::sync::Semaphore;

enum Source {
    Live(live::Pool),
    Offline(snapshot::Snapshot),
}

struct Move {
    source: Arc<Source>,
    ops: Vec<tools::Operation>,
    slots: Arc<Semaphore>,
    writes: Arc<Semaphore>,
}

impl Move {
    async fn execute(&self, request: CallToolRequestParams) -> Result<Value> {
        let Some(op) = self.ops.iter().find(|op| op.tool.name == request.name) else {
            bail!("Unknown Move tool")
        };
        let args = Value::Object(request.arguments.unwrap_or_default());
        if let Err(error) = op.validator.validate(&args) {
            bail!("Check {}: {}", error.instance_path(), error)
        }
        let write = if op.read {
            None
        } else {
            Some(self.writes.clone().acquire_owned().await?)
        };
        let permit = self.slots.clone().acquire_owned().await?;
        let source = self.source.clone();
        let read = op.read;
        tokio::task::spawn_blocking(move || {
            let _permits = (permit, write);
            match &*source {
                Source::Live(pool) => pool.call(&request.name, args, read),
                Source::Offline(snapshot) => snapshot.call(&request.name, args),
            }
        })
        .await?
    }
}

impl ServerHandler for Move {
    fn get_info(&self) -> ServerConfig {
        let instructions = match &*self.source {
            Source::Live(_) => include_str!("../skills/move-journal/SKILL.md"),
            Source::Offline(_) => {
                "Exported summary only. Weights are kg. Plank reps are seconds. Drafts need manual import."
            }
        };
        ServerConfig::new(ServerCapabilities::builder().enable_tools().build())
            .with_instructions(instructions)
    }

    async fn list_tools(
        &self,
        _: Option<PaginatedRequestParams>,
        _: RequestContext<RoleServer>,
    ) -> Result<ListToolsResult, ErrorData> {
        Ok(ListToolsResult::with_all_items(
            self.ops.iter().map(|op| op.tool.clone()).collect(),
        ))
    }

    async fn call_tool(
        &self,
        request: CallToolRequestParams,
        _: RequestContext<RoleServer>,
    ) -> Result<CallToolResponse, ErrorData> {
        Ok(match self.execute(request).await {
            Ok(data) => CallToolResult::structured(data),
            Err(error) => CallToolResult::error(vec![ContentBlock::text(error.to_string())]),
        }
        .into())
    }
}

const USAGE: &str =
    "Usage: move-mcp --config | --pair | --live | SUMMARY.json [--drafts DIRECTORY]";

#[tokio::main(worker_threads = 2)]
async fn main() -> Result<()> {
    let args: Vec<_> = std::env::args().skip(1).collect();
    let (source, drafts) = match args.as_slice() {
        [mode] if mode == "--help" || mode == "-h" => {
            println!("{USAGE}");
            return Ok(());
        }
        [mode] if mode == "--config" => {
            let config = serde_json::json!({"mcpServers":{"move":{"command":std::env::current_exe()?,"args":["--live"]}}});
            println!("{}", serde_json::to_string_pretty(&config)?);
            return Ok(());
        }
        [mode] if mode == "--pair" => return live::pair(),
        [mode] if mode == "--live" => (Source::Live(live::Pool::default()), false),
        [file] if !file.starts_with('-') => (
            Source::Offline(snapshot::Snapshot::load(file, None)?),
            false,
        ),
        [file, flag, dir] if !file.starts_with('-') && flag == "--drafts" => (
            Source::Offline(snapshot::Snapshot::load(file, Some(dir.into()))?),
            true,
        ),
        _ => bail!("{USAGE}"),
    };
    let ops = tools::operations(matches!(source, Source::Live(_)), drafts);
    Move {
        source: Arc::new(source),
        ops,
        slots: Arc::new(Semaphore::new(4)),
        writes: Arc::new(Semaphore::new(1)),
    }
    .serve(rmcp::transport::stdio())
    .await?
    .waiting()
    .await?;
    Ok(())
}
