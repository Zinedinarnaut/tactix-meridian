//! Local Dot control plane. Only fixed operation codes cross an owner-only
//! Unix socket. All policy proposals originate here, from measured comparisons.
use crate::{
    Lane, Result, benchmark,
    mesh::{self, Mesh},
    optimizer::{self, DEFAULTS, LOSS_DEFAULTS, Observation, WINDOW},
    receipts::{self, Action, Revision},
};
use atlas_zero::RouteProgram as Leaf;
use serde_json::{Value, json};
use std::{
    fs::{self, OpenOptions},
    io,
    os::unix::fs::{FileTypeExt, OpenOptionsExt, PermissionsExt},
    path::{Path, PathBuf},
    sync::{Arc, RwLock},
    time::Duration,
};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    net::{UnixListener, UnixStream},
    task::JoinHandle,
    time::timeout,
};

pub type Policy = Arc<RwLock<[Leaf; 4]>>;
fn leaves(weights: [u16; 4], loss: [u16; 4]) -> Result<[Leaf; 4]> {
    let mut output = Lane::ALL.map(optimizer::baseline);
    for lane in Lane::ALL {
        let i = lane as usize;
        let leaf = Leaf::from_weights(weights[i], loss[i])?;
        if !optimizer::regression(lane, &leaf) {
            return Err("invalid MEN leaf".into());
        }
        output[i] = leaf;
    }
    Ok(output)
}

pub fn initial(dir: &Path) -> Policy {
    let policy = receipts::load(dir)
        .and_then(|r| leaves(r.weights, r.loss))
        .unwrap_or_else(|_| Lane::ALL.map(optimizer::baseline));
    Arc::new(RwLock::new(policy))
}

struct Engine {
    dir: PathBuf,
    base: Revision,
    policy: Policy,
    peers: usize,
    paused: bool,
    observed: usize,
    rows: [Vec<Observation>; 4],
    last: Option<&'static str>,
}
impl Engine {
    fn new(dir: &Path, policy: Policy) -> Result<Self> {
        let base = receipts::load(dir)?;
        *policy.write().unwrap() = leaves(base.weights, base.loss)?;
        Ok(Self {
            dir: dir.to_owned(),
            base,
            policy,
            peers: mesh::peer_count(dir)?,
            paused: false,
            observed: 0,
            rows: Default::default(),
            last: None,
        })
    }
    fn response(&self, action: &str, before: &Revision) -> Value {
        json!({"peers":self.peers,"before":before.weights,"after":self.base.weights,
            "loss_before":before.loss,"loss_after":self.base.loss,"revision":&self.base.id[..12],
            "changed":(before.weights,before.loss)!=(self.base.weights,self.base.loss),
            "observations":self.observed,"optimized":(self.base.weights,self.base.loss)!=(DEFAULTS,LOSS_DEFAULTS),
            "paused":self.paused,"can_rollback":self.base.can_rollback(),"result":action,"benchmark":null})
    }
    fn update(
        &mut self,
        weights: [u16; 4],
        loss: [u16; 4],
        action: Action,
        evidence: &[u8],
    ) -> Result<()> {
        let next = leaves(weights, loss)?;
        let rev = receipts::commit(&self.dir, &self.base, weights, loss, action, evidence)?;
        // One swap, after validation and durable publication. No live streams move.
        *self.policy.write().unwrap() = next;
        self.base = rev;
        Ok(())
    }
    fn tune(&mut self, minimum: usize) -> Result<&'static str> {
        let mut next = self.base.weights;
        let mut loss = self.base.loss;
        let mut evidence = vec![];
        let mut tested = false;
        for lane in Lane::ALL {
            let i = lane as usize;
            if self.rows[i].len() < minimum {
                continue;
            }
            tested = true;
            // Consume once. A manual request can't reuse validation results.
            let rows = std::mem::take(&mut self.rows[i]);
            let leaf = Leaf::from_weights(next[i], loss[i])?;
            if let Some((candidate, proof)) = optimizer::propose(lane, &leaf, &rows) {
                next[i] = candidate.weight();
                loss[i] = candidate.loss_quarters();
                evidence.push(proof);
            }
        }
        if !tested {
            return Ok("collecting");
        }
        if self.base.weights == next && self.base.loss == loss {
            return Ok("unchanged");
        }
        self.update(
            next,
            loss,
            Action::Optimize,
            &serde_json::to_vec(&evidence)?,
        )?;
        Ok("applied")
    }

    fn record(&mut self, index: usize, row: Observation) -> Result<()> {
        if self.paused {
            return Ok(());
        }
        self.observed = self.observed.saturating_add(1);
        self.rows[index].push(row);
        if self.rows[index].len() == WINDOW {
            self.last = Some("failed");
            self.last = Some(self.tune(WINDOW)?);
        }
        Ok(())
    }

    fn handle(&mut self, mode: &str, online: bool) -> Result<Value> {
        let before = self.base.clone();
        let action =
            match mode {
                "status" => "status",
                "inspect" => {
                    let mut report = self.response("inspect", &before);
                    let programs = self.policy.read().unwrap().clone();
                    let mut views = Vec::new();
                    for p in programs {
                        views.push(atlas_zero::program::Program::verify(p.bytes())?.disassemble());
                    }
                    report["programs"] = json!(views);
                    return Ok(report);
                }
                "history" => {
                    let mut reply = self.response("history", &before);
                    let records = receipts::history(&self.dir, &before)?;
                    reply["history"]=Value::Array(records.iter().map(|r|json!({
                    "id":&r.id[..12],"action":r.action,"weights":r.weights,"loss":r.loss
                })).collect());
                    return Ok(reply);
                }
                "reset" | "rollback" => {
                    if mode == "rollback" {
                        let Some(previous) = receipts::previous(&self.dir, &before)? else {
                            return Ok(self.response("no_previous", &before));
                        };
                        self.update(
                            previous.weights,
                            previous.loss,
                            Action::Rollback,
                            previous.id.as_bytes(),
                        )?;
                    } else {
                        self.update(
                            DEFAULTS,
                            LOSS_DEFAULTS,
                            Action::Reset,
                            b"explicit local reset",
                        )?;
                    }
                    self.rows = Default::default();
                    self.observed = 0;
                    self.paused = online;
                    self.last = None;
                    mode
                }
                "optimize" if self.peers < 2 => {
                    self.paused = false;
                    "single_peer"
                }
                "optimize" if !online => "offline",
                "optimize" => {
                    self.paused = false;
                    let result = self.tune(optimizer::MANUAL)?;
                    if result != "collecting" {
                        self.last = Some(result);
                    }
                    result
                }
                _ => return Err("unknown local operation".into()),
            };
        let mut reply = self.response(action, &before);
        reply["last"] = json!(self.last);
        reply["pending"] = json!(self.rows.iter().map(Vec::len).max());
        Ok(reply)
    }
}

const SOCKET: &str = "dot-routing.sock";

fn control_guard(dir: &Path) -> Result<fs::File> {
    let guard = OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(false)
        .mode(0o600)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(dir.join("dot-routing.lock"))?;
    if !guard.metadata()?.is_file() {
        return Err("invalid control lock".into());
    }
    guard.try_lock()?;
    Ok(guard)
}

fn listen(dir: &Path) -> Result<(fs::File, UnixListener)> {
    let guard = control_guard(dir)?;
    let path = dir.join(SOCKET);
    if let Ok(meta) = path.symlink_metadata() {
        if !meta.file_type().is_socket() {
            return Err("unexpected control path".into());
        }
        fs::remove_file(&path)?;
    }
    let listener = UnixListener::bind(&path)?;
    fs::set_permissions(path, fs::Permissions::from_mode(0o600))?;
    Ok((guard, listener))
}

async fn respond(mut stream: UnixStream, engine: &mut Engine) -> Result<()> {
    let mode = match stream.read_u8().await? {
        0 => "status",
        1 => "optimize",
        2 => "reset",
        3 => "history",
        4 => "rollback",
        5 => "inspect",
        _ => return Err("unknown local command".into()),
    };
    let reply = engine.handle(mode, true)?;
    stream.write_all(&serde_json::to_vec(&reply)?).await?;
    stream.shutdown().await?;
    Ok(())
}

// Each lane samples only its paired servers. A failed comparison breaks the
// window. No samples are persisted or sent to a model. Production policy
// updates are deliberately serialised with reset and explicit requests.
pub fn launch(dir: &Path, lanes: Vec<Arc<Mesh>>, policy: Policy) -> Option<JoinHandle<()>> {
    launch_with_interval(dir, lanes, policy, Duration::from_secs(15))
}

pub(super) fn launch_with_interval(
    dir: &Path,
    lanes: Vec<Arc<Mesh>>,
    policy: Policy,
    period: Duration,
) -> Option<JoinHandle<()>> {
    // Reload after taking the same lock as offline writers. Even a single
    // gateway serves local readbacks and resets, but collects no comparisons.
    let mut attempts = 0;
    let (guard, listener) = loop {
        match listen(dir) {
            Ok(pair) => break pair,
            Err(e)
                if matches!(
                    e.downcast_ref::<std::fs::TryLockError>(),
                    Some(std::fs::TryLockError::WouldBlock)
                ) && attempts < 25 =>
            {
                attempts += 1;
                std::thread::sleep(Duration::from_millis(10));
            }
            Err(_) => return None,
        }
    };
    let mut engine = Engine::new(dir, policy).ok()?;
    Some(tokio::spawn(async move {
        let _guard = guard;
        let mut samples = tokio::task::JoinSet::new();
        let mut tick = tokio::time::interval(period);
        tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
        // Skip startup while the tunnels are negotiating.
        tick.tick().await;
        loop {
            tokio::select! {
                request=listener.accept()=>{
                    match request {
                        Ok((stream,_))=>{
                            let _=timeout(Duration::from_secs(1),respond(stream,&mut engine)).await;
                            if engine.paused {samples.shutdown().await;}
                        }
                        Err(_)=>tokio::time::sleep(Duration::from_millis(200)).await,
                    }
                }
                _=tick.tick(), if !engine.paused && samples.is_empty()=>{
                    for mesh in &lanes {
                        if mesh.can_compare(){
                            let mesh=mesh.clone();
                            samples.spawn(async move{(mesh.lane() as usize,mesh.observe().await)});
                        }
                    }
                }
                Some(Ok((index,data)))=samples.join_next(),if !samples.is_empty()=>{
                    match data{
                        Some(row)=>{let _=engine.record(index,row);}
                        None=>engine.rows[index].clear(),
                    }
                }
            }
        }
    }))
}

pub async fn command(dir: &Path, mode: &str) -> Result<Value> {
    if mode == "benchmark" {
        let engine = Engine::new(dir, initial(dir))?;
        let mut reply = engine.response("benchmark", &engine.base);
        reply["benchmark"] = serde_json::to_value(benchmark::run())?;
        return Ok(reply);
    }
    let op = match mode {
        "status" => 0,
        "optimize" => 1,
        "reset" => 2,
        "history" => 3,
        "rollback" => 4,
        "inspect" => 5,
        _ => return Err("unknown command".into()),
    };
    let stream = timeout(
        Duration::from_secs(1),
        UnixStream::connect(dir.join(SOCKET)),
    )
    .await?;
    match stream {
        Ok(mut stream) => {
            timeout(Duration::from_secs(4), async {
                stream.write_all(&[op]).await?;
                let mut data = vec![];
                stream.take(8193).read_to_end(&mut data).await?;
                if data.len() > 8192 {
                    return Err("invalid control response".into());
                }
                Ok(serde_json::from_slice(&data)?)
            })
            .await?
        }
        Err(e)
            if matches!(
                e.kind(),
                io::ErrorKind::NotFound | io::ErrorKind::ConnectionRefused
            ) =>
        {
            let _guard = if matches!(mode, "reset" | "rollback") {
                Some(control_guard(dir)?)
            } else {
                None
            };
            let mut engine = Engine::new(dir, initial(dir))?;
            engine.handle(mode, false)
        }
        Err(e) => Err(e.into()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::private_write;
    use tempfile::TempDir;

    fn directory() -> Result<TempDir> {
        let dir = tempfile::tempdir()?;
        fs::set_permissions(dir.path(), fs::Permissions::from_mode(0o700))?;
        private_write(
            &dir.path().join("routes.json"),
            &json!({"peers":[
                {"address":"127.0.0.1","base_port":4000},
                {"address":"127.0.0.1","base_port":5000,"pair":"second"}
            ]}),
        )?;
        Ok(dir)
    }

    #[test]
    fn autonomous_tuning_survives_restart_and_explicit_reset() -> Result<()> {
        let dir = directory()?;
        let policy = initial(dir.path());
        let mut engine = Engine::new(dir.path(), policy.clone())?;
        let lane = Lane::Browser;
        for row in optimizer::fixture(lane) {
            engine.record(lane as usize, row)?;
        }
        assert_eq!(engine.last, Some("applied"));
        let tuned = policy.read().unwrap()[0].clone();
        assert_ne!(tuned, optimizer::baseline(lane));
        assert_eq!(initial(dir.path()).read().unwrap()[0], tuned);
        assert_eq!(engine.handle("optimize", true)?["result"], "collecting");
        let reset = engine.handle("reset", true)?;
        assert_eq!(reset["changed"], true);
        assert_eq!(reset["paused"], true);
        for row in optimizer::fixture(lane) {
            engine.record(0, row)?
        }
        assert_eq!(policy.read().unwrap()[0], optimizer::baseline(lane));
        assert_eq!(engine.observed, 0);
        assert_eq!(receipts::load(dir.path())?.weights, DEFAULTS);
        Ok(())
    }

    #[tokio::test]
    async fn dot_ipc_controls_only_verified_local_operations() -> Result<()> {
        let dir = directory()?;
        let policy = initial(dir.path());
        let mut engine = Engine::new(dir.path(), policy.clone())?;
        assert_eq!(command(dir.path(), "optimize").await?["result"], "offline");
        assert!(command(dir.path(), "edit").await.is_err());
        let (_lock, listener) = listen(dir.path())?;
        assert!(listen(dir.path()).is_err());
        for row in optimizer::fixture(Lane::Agent)
            .into_iter()
            .take(optimizer::MANUAL)
        {
            engine.record(2, row)?;
        }
        let work = tokio::spawn(async move {
            for _ in 0..5 {
                let (conn, _) = listener.accept().await?;
                respond(conn, &mut engine).await?;
            }
            Ok::<_, Box<dyn std::error::Error + Send + Sync>>(())
        });
        assert_eq!(
            command(dir.path(), "status").await?["pending"],
            optimizer::MANUAL
        );
        let reply = command(dir.path(), "optimize").await?;
        assert_eq!(reply["result"], "applied");
        assert_eq!(reply["changed"], true);
        assert_eq!(command(dir.path(), "status").await?["pending"], 0);
        assert_ne!(policy.read().unwrap()[2], optimizer::baseline(Lane::Agent));
        assert_eq!(command(dir.path(), "reset").await?["paused"], true);
        assert_eq!(command(dir.path(), "optimize").await?["paused"], false);
        assert_eq!(policy.read().unwrap()[2], optimizer::baseline(Lane::Agent));
        work.await??;
        Ok(())
    }

    #[tokio::test]
    async fn no_second_peer_means_no_synthetic_promotion() -> Result<()> {
        let d = directory()?;
        fs::write(
            d.path().join("routes.json"),
            br#"{"peers":[{"address":"127.0.0.1","base_port":4000}]}"#,
        )?;
        let r = command(d.path(), "optimize").await?;
        assert_eq!(r["result"], "single_peer");
        assert_eq!(r["changed"], false);
        assert!(!d.path().join("zero").exists());
        Ok(())
    }
    #[tokio::test]
    async fn loss_only_update_and_rollback_traverse_real_ipc() -> Result<()> {
        let dir = directory()?;
        let policy = initial(dir.path());
        let mut engine = Engine::new(dir.path(), policy.clone())?;
        let (_lock, listener) = listen(dir.path())?;
        let default = engine.base.clone();
        assert_eq!(engine.handle("rollback", true)?["result"], "no_previous");
        for _ in 0..WINDOW {
            engine.record(
                2,
                vec![
                    (
                        optimizer::Features {
                            rtt: 1000,
                            active: 0,
                            loss: 4000,
                        },
                        9500,
                    ),
                    (
                        optimizer::Features {
                            rtt: 6200,
                            active: 0,
                            loss: 0,
                        },
                        6200,
                    ),
                ],
            )?;
        }
        assert_eq!(engine.base.loss, [4, 4, 6, 4]);
        assert_eq!(engine.base.weights, DEFAULTS);
        let report = engine.handle("inspect", true)?;
        let text = report["programs"][2].as_str().unwrap();
        let check = Leaf::verify(&atlas_zero::parse_hex(text, 28)?)?;
        assert_eq!(check.loss_quarters(), 6);
        assert_eq!(initial(dir.path()).read().unwrap()[2].loss_quarters(), 6);
        let server = tokio::spawn(async move {
            for _ in 0..4 {
                let (stream, _) = listener.accept().await?;
                respond(stream, &mut engine).await?;
            }
            Ok::<_, Box<dyn std::error::Error + Send + Sync>>(())
        });
        let first = command(dir.path(), "history").await?;
        assert_eq!(first["history"][0]["action"], "optimize");
        assert_eq!(first["history"][1]["action"], "default");
        let undo = command(dir.path(), "rollback").await?;
        assert_eq!(undo["changed"], true);
        assert_eq!(undo["loss_before"][2], 6);
        assert_eq!(undo["loss_after"][2], 4);
        assert_eq!(undo["paused"], true);
        assert_eq!(policy.read().unwrap()[2], optimizer::baseline(Lane::Agent));
        let history = command(dir.path(), "history").await?;
        assert_eq!(history["history"][0]["action"], "rollback");
        assert_eq!(history["history"].as_array().unwrap().len(), 3);
        assert_ne!(receipts::load(dir.path())?.id, default.id);
        assert_eq!(
            command(dir.path(), "rollback").await?["result"],
            "no_previous"
        );
        server.await??;
        Ok(())
    }
    #[tokio::test]
    async fn startup_and_offline_changes_are_serialised() -> Result<()> {
        let dir = directory()?;
        let stale = initial(dir.path());
        let guard = control_guard(dir.path())?;
        assert!(command(dir.path(), "reset").await.is_err());
        assert!(command(dir.path(), "rollback").await.is_err());
        let mut changed = DEFAULTS;
        changed[2] = 800;
        receipts::commit(
            dir.path(),
            &receipts::load(dir.path())?,
            changed,
            LOSS_DEFAULTS,
            Action::Optimize,
            b"new",
        )?;
        let writer = std::thread::spawn(move || {
            std::thread::sleep(Duration::from_millis(35));
            drop(guard);
        });
        let live = launch(dir.path(), vec![], stale.clone()).unwrap();
        writer.join().unwrap();
        assert_eq!(stale.read().unwrap()[2].weight(), 800);
        assert_eq!(command(dir.path(), "reset").await?["paused"], true);
        assert_eq!(stale.read().unwrap()[2].weight(), DEFAULTS[2]);
        live.abort();
        Ok(())
    }
}
