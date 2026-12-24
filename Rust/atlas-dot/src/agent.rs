//! Signed-in Dot clients submit tasks. Only the worker chooses how to run them.
//! Never retry a start after a lost acknowledgement or persist prompts in jobs.
use crate::{App, Fault, Owner, Result};
use axum::{extract::Path, Extension, Json};
use serde::{Deserialize, Serialize};
use std::{io, time::Duration};
use tokio::{
    io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader},
    net::UnixStream,
    time::timeout,
};
use uuid::Uuid;

const SOCKET: &str = "/run/atlas-dot-agent.sock";
const MAX_TASK: usize = 3_000;
const MAX_OUTPUT: usize = 12_000;
// Allow JSON escaping, even when the broker encodes all Unicode as ASCII.
const MAX_LINE: u64 = (MAX_OUTPUT * 6 + 256) as u64;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Task {
    task: String,
}

impl Task {
    fn valid(&self) -> bool {
        self.task.len() <= MAX_TASK
            && !self.task.trim().is_empty()
            && self
                .task
                .chars()
                .all(|c| !c.is_control() || matches!(c, '\n' | '\r' | '\t'))
    }
}

#[derive(Serialize)]
#[serde(tag = "op", rename_all = "lowercase")]
enum Command<'a> {
    Start { task: &'a str },
    Status { id: Uuid },
    Cancel { id: Uuid },
}

#[derive(Serialize)]
struct Packet<'a> {
    owner: &'a str,
    #[serde(flatten)]
    command: Command<'a>,
}

#[derive(Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "lowercase")]
enum Status {
    Queued,
    Running,
    Succeeded,
    Failed,
    Cancelled,
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Receipt {
    id: Uuid,
    status: Status,
    #[serde(skip_serializing_if = "Option::is_none")]
    output: Option<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "lowercase")]
enum Problem {
    Busy,
    Unavailable,
    Missing,
    Invalid,
}

#[derive(Deserialize)]
#[serde(untagged, deny_unknown_fields)]
enum WorkerReply {
    Receipt(Receipt),
    Error { error: Problem },
}

fn decode(line: &[u8], command: &Command<'_>) -> Result<Receipt> {
    let mut receipt = match serde_json::from_slice(line).map_err(|_| Fault::Unavailable)? {
        WorkerReply::Receipt(receipt) => receipt,
        WorkerReply::Error { error } => {
            return Err(match error {
                Problem::Busy => Fault::Busy,
                Problem::Unavailable => Fault::Unavailable,
                Problem::Missing => Fault::Missing,
                Problem::Invalid => Fault::Invalid("Invalid agent task."),
            });
        }
    };
    if receipt.id.is_nil() {
        return Err(Fault::Unavailable);
    }
    match command {
        Command::Start { .. } => {
            if receipt.status != Status::Queued
                || receipt.output.as_ref().is_some_and(|s| !s.is_empty())
            {
                return Err(Fault::Unavailable);
            }
            receipt.output = None;
        }
        Command::Status { id } | Command::Cancel { id } => {
            if receipt.id != *id || receipt.output.as_ref().is_none_or(|s| s.len() > MAX_OUTPUT) {
                return Err(Fault::Unavailable);
            }
        }
    }
    Ok(receipt)
}

async fn exchange(path: &std::path::Path, packet: &[u8]) -> io::Result<Vec<u8>> {
    let mut stream = UnixStream::connect(path).await?;
    stream.write_all(packet).await?;
    let mut line = Vec::new();
    BufReader::new(stream.take(MAX_LINE))
        .read_until(b'\n', &mut line)
        .await?;
    if !line.ends_with(b"\n") {
        return Err(io::ErrorKind::InvalidData.into());
    }
    Ok(line)
}

async fn relay(path: &std::path::Path, owner: &str, command: Command<'_>) -> Result<Json<Receipt>> {
    if matches!(&command, Command::Status { id } | Command::Cancel { id } if id.is_nil()) {
        return Err(Fault::Invalid("Invalid agent task ID."));
    }
    let packet = Packet { owner, command };
    let mut bytes = serde_json::to_vec(&packet).map_err(|_| Fault::Unavailable)?;
    bytes.push(b'\n');
    let line = timeout(Duration::from_secs(3), exchange(path, &bytes))
        .await
        .map_err(|_| Fault::Unavailable)?
        .map_err(|_| Fault::Unavailable)?;
    decode(&line, &packet.command).map(Json)
}

pub(super) async fn start(
    service: App,
    Extension(owner): Owner,
    Json(input): Json<Task>,
) -> Result<Json<Receipt>> {
    if !input.valid() {
        return Err(Fault::Invalid("Invalid agent task."));
    }
    service.owners.admit_agent_start(&owner)?;
    relay(
        SOCKET.as_ref(),
        &owner,
        Command::Start { task: &input.task },
    )
    .await
}

pub(super) async fn status(Extension(owner): Owner, Path(id): Path<Uuid>) -> Result<Json<Receipt>> {
    relay(SOCKET.as_ref(), &owner, Command::Status { id }).await
}

pub(super) async fn cancel(Extension(owner): Owner, Path(id): Path<Uuid>) -> Result<Json<Receipt>> {
    relay(SOCKET.as_ref(), &owner, Command::Cancel { id }).await
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::{json, Value};
    use tokio::net::UnixListener;

    #[test]
    fn task_is_bounded_utf8_and_cannot_inject_worker_fields() {
        let valid = |value| serde_json::from_value::<Task>(value).is_ok_and(|task| task.valid());
        assert!(valid(json!({"task":"one\r\ntwo\tthree"})));
        assert!(valid(json!({"task":"🦀".repeat(750)})));
        for value in [
            json!({"task":"   \t"}),
            json!({"task":"x\u{0}y"}),
            json!({"task":"🦀".repeat(751)}),
            json!({"task":"example","owner":"spoof"}),
            json!({"task":"example","command":"arbitrary"}),
            json!({"task":"example","op":"cancel"}),
            json!({"task":{"text":"not-a-string"}}),
        ] {
            assert!(!valid(value));
        }
    }

    #[test]
    fn verify_id_status_and_output_before_returning_worker_data() {
        let id = Uuid::new_v4();
        let check = |value: Value| {
            decode(
                &serde_json::to_vec(&value).unwrap(),
                &Command::Status { id },
            )
        };
        for status in ["queued", "running", "succeeded", "failed", "cancelled"] {
            assert!(check(json!({"id":id,"status":status,"output":""})).is_ok());
        }
        assert!(check(json!({"id":id,"status":"succeeded","output":"🦀".repeat(3000)})).is_ok());
        for value in [
            json!({"id":Uuid::new_v4(),"status":"running","output":""}),
            json!({"id":id,"status":"unknown","output":""}),
            json!({"id":id,"status":"succeeded","output":"🦀".repeat(3001)}),
            json!({"id":id,"status":"succeeded"}),
            json!({"id":id,"status":"running","output":"","extra":"secret"}),
            json!({"id":id,"status":"failed","output":"","error":"invalid"}),
            json!({"error":"busy","extra":"untrusted"}),
            json!({"error":"unknown"}),
        ] {
            assert!(matches!(check(value), Err(Fault::Unavailable)));
        }
        assert!(matches!(check(json!({"error":"busy"})), Err(Fault::Busy)));
        assert!(matches!(
            check(json!({"error":"missing"})),
            Err(Fault::Missing)
        ));
        assert!(matches!(
            check(json!({"error":"invalid"})),
            Err(Fault::Invalid(_))
        ));
        assert!(matches!(
            check(json!({"error":"unavailable"})),
            Err(Fault::Unavailable)
        ));

        for value in [
            json!({"id":Uuid::nil(),"status":"queued"}),
            json!({"id":id,"status":"running"}),
            json!({"id":id,"status":"queued","output":"unrequested"}),
        ] {
            assert!(decode(
                &serde_json::to_vec(&value).unwrap(),
                &Command::Start { task: "x" }
            )
            .is_err());
        }
    }

    #[tokio::test]
    async fn worker_protocol_is_single_use_bounded_and_owner_scoped() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("agent.sock");
        let listener = UnixListener::bind(&path).unwrap();
        let owner = "b".repeat(64);
        let task = "Count\nthe words in this task.";
        let id = Uuid::new_v4();
        let commands = [
            Command::Start { task },
            Command::Status { id },
            Command::Cancel { id },
        ];
        let requests = [
            json!({"owner":owner,"op":"start","task":task}),
            json!({"owner":owner,"op":"status","id":id}),
            json!({"owner":owner,"op":"cancel","id":id}),
        ];
        let replies = [
            json!({"id":id,"status":"queued"}),
            json!({"id":id,"status":"running","output":""}),
            json!({"id":id,"status":"cancelled","output":""}),
        ];
        for ((command, expected), reply) in commands.into_iter().zip(requests).zip(replies) {
            let worker = async {
                let (mut conn, _) = listener.accept().await.unwrap();
                let mut line = String::new();
                BufReader::new(&mut conn)
                    .read_line(&mut line)
                    .await
                    .unwrap();
                assert_eq!(serde_json::from_str::<Value>(&line).unwrap(), expected);
                conn.write_all(format!("{reply}\n").as_bytes())
                    .await
                    .unwrap();
            };
            let ((), result) = tokio::join!(worker, relay(&path, &owner, command));
            assert_eq!(serde_json::to_value(result.unwrap().0).unwrap(), reply);
        }
        for bad in [
            json!({"id":id,"status":"queued"}).to_string(),
            format!(
                "{}{}\n",
                json!({"id":id,"status":"queued"}),
                " ".repeat(MAX_LINE as usize)
            ),
        ] {
            let worker = async {
                let (mut conn, _) = listener.accept().await.unwrap();
                BufReader::new(&mut conn)
                    .read_line(&mut String::new())
                    .await
                    .unwrap();
                let _ = conn.write_all(bad.as_bytes()).await;
            };
            let ((), result) = tokio::join!(worker, relay(&path, &owner, Command::Start { task }));
            assert!(matches!(result, Err(Fault::Unavailable)));
        }
        drop(listener);
        assert!(matches!(
            relay(&path, &owner, Command::Cancel { id: Uuid::nil() }).await,
            Err(Fault::Invalid(_))
        ));
        assert!(matches!(
            relay(&path, &owner, Command::Status { id }).await,
            Err(Fault::Unavailable)
        ));
    }
}
