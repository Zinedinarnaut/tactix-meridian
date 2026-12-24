//! Run the same executable and pipe contract as the bundled Atlas controller.
use serde_json::{Value, json};
use std::process::Stdio;
use std::time::Duration;
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader, Lines};
use tokio::process::{Child, ChildStdout, Command};
use tokio::time::timeout;

struct Lab {
    process: Child,
    output: Lines<BufReader<ChildStdout>>,
}

impl Lab {
    fn launch() -> Self {
        let mut process = Command::new(env!("CARGO_BIN_EXE_atlas-circuit"))
            .arg("lab")
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .kill_on_drop(true)
            .spawn()
            .unwrap();
        let output = BufReader::new(process.stdout.take().unwrap()).lines();
        Self { process, output }
    }

    async fn write(&mut self, command: &str) {
        self.process
            .stdin
            .as_mut()
            .unwrap()
            .write_all(command.as_bytes())
            .await
            .unwrap();
    }

    async fn read(&mut self, generation: u64, middle: bool) -> Value {
        let line = timeout(Duration::from_secs(12), self.output.next_line())
            .await
            .unwrap()
            .unwrap()
            .unwrap();
        let mut state: Value = serde_json::from_str(&line).unwrap();
        let result = state["result"].take();
        // No sockets, pin material or test payloads cross the app pipe.
        assert_eq!(
            state,
            json!({
                "generation": generation,
                "running": {"gateway":true, "entry":true, "middle":middle, "exit":true},
                "result": null
            })
        );
        if !result.is_null() {
            assert_eq!(result.as_object().unwrap().len(), 3);
            assert!(result["elapsedMs"].as_f64().unwrap() >= 0.0);
            assert_eq!(result["originHits"], u32::from(middle));
            assert_eq!(result["status"], if middle { "passed" } else { "blocked" });
        }
        result
    }

    async fn finish(mut self, success: bool) {
        // Keep the input open unless testing EOF. wait() otherwise closes it
        // and could hide a controller that ignores quit or oversized lines.
        let _input = self.process.stdin.take();
        let status = timeout(Duration::from_secs(4), self.process.wait())
            .await
            .unwrap()
            .unwrap();
        assert_eq!(status.success(), success);
        assert!(self.output.next_line().await.unwrap().is_none());
    }
}

#[tokio::test]
async fn fresh_outage_rebuild_and_quit() {
    let mut lab = Lab::launch();
    assert!(lab.read(1, true).await.is_null());
    lab.write("probe\n").await;
    let passed = lab.read(1, true).await;
    assert!(!passed.is_null());
    lab.write("state\n").await;
    assert_eq!(lab.read(1, true).await, passed);
    lab.write("pause\n").await;
    assert!(lab.read(1, false).await.is_null());
    lab.write("probe\n").await;
    assert!(!lab.read(1, false).await.is_null());
    lab.write("rebuild\n").await;
    assert!(lab.read(2, true).await.is_null());
    lab.write("probe\n").await;
    assert!(!lab.read(2, true).await.is_null());
    lab.write("quit\n").await;
    lab.finish(true).await;
}

#[tokio::test]
async fn controller_exits_when_app_closes_the_pipe() {
    let mut lab = Lab::launch();
    lab.read(1, true).await;
    lab.process.stdin.take();
    lab.finish(true).await;
}

#[tokio::test]
async fn arbitrary_destinations_and_unbounded_input_are_rejected() {
    for command in ["probe host\n", "0123456789abcdef"] {
        let mut lab = Lab::launch();
        lab.read(1, true).await;
        lab.write(command).await;
        lab.finish(false).await;
    }
}
