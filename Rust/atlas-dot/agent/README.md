# Dot agent tasks

In a regular Dot chat connected to Dot Cloud, choose **+ → Agent task…** or type `/agent Calculate the first 30 primes in Python and check the count.` Review the text and choose **Run once**. Only the approved task goes to the worker. Stop requests cancellation. Avoid secrets. The provider receives the task and observations, including command output. Results are temporary and the workspace is discarded. Use the ordinary browser tools for websites.

## Runtime

Meridian uses the [NOCA v0.0.1 release](https://github.com/NVIDIA/NOCA/tree/9f8e5467dd15b950cb00017c225e88d0e4275787) and its locked Python dependencies. The separate browser worker continues to use NOCA Lite. The full Orchestrator handles planning, dependency ordering, execution, replanning and assessment here. Only terminal steps are enabled. The adapter maps the provider's structured JSON to typed calls and requires a successful terminal observation for each satisfied requirement.

- `POST /v1/browser/dot/agent` takes a task of up to 3,000 UTF-8 bytes. Poll with GET or cancel with DELETE at the same path plus `/{id}`. The Rust API requires the configured host, existing account authentication and an allowlisted owner. It enforces four starts per minute per owner. It never retries a start.
- Only the owner digest, prompt and job ID cross the private queue socket as needed. One job runs at a time. The broker retains up to 32 receipts for five minutes in memory and returns at most 12,000 bytes per result. The planner's temporary task state lives in a memory-backed directory. The worker logs counts and status codes.
- The service reads an existing encrypted model credential. It calls the hosted GPT-OSS 120B model, budgets provider requests and paces usage for the [8K tokens per minute tier](https://console.groq.com/docs/rate-limits). Other consumers can still exhaust that allowance. The model does not run on the Pi.
- The terminal service is the pinned NOCA TerminalService inside a separate systemd service per job, under a dynamic user. It runs a persistent Bash session inside a restricted filesystem with no outbound network, credentials, user profiles or attached files. The application does not offer host file, desktop, browser or transfer tools here. Keep both private socket groups limited to the services in this directory.
- Each task has 230 seconds, four plan steps and twelve model requests including retries. The terminal has a 64 MiB workspace, 256 MiB memory limit, one CPU and 12 seconds per command. Closing the socket tears down the task. No root shell, new public listener, desktop session or GPU is required for tasks.

## Provisioning

Use a 64-bit systemd host with Python 3.12 at `/usr/bin/python3`, uv, Bash and the existing Dot service with encrypted credential at `/etc/atlas-dot/groq.cred`. Prepare from a trusted checkout. Keep the release's LICENSE, NOTICE and third-party notices. Review the service constraints before installing on other distributions. The pinned Python environment must match the terminal interpreter. Run from Rust/atlas-dot.

```sh
cargo test --locked
cargo build --locked --release
stage=$(mktemp -d)
cp -R agent "$stage/"
cp target/release/atlas-dot "$stage/atlas-dot"
cd "$stage"
git clone --depth 1 --branch v0.0.1 https://github.com/NVIDIA/NOCA.git vendor
test "$(git -C vendor rev-parse HEAD)" = 9f8e5467dd15b950cb00017c225e88d0e4275787 || exit 1
uv sync --project vendor/agent --frozen --no-dev --no-install-project --python /usr/bin/python3
sudo bash agent/install-runtime.sh
sudo bash agent/install-worker.sh
(cd agent && PYTHONPATH=/opt/atlas-noca /opt/atlas-noca/venv/bin/python -B -m unittest test_agent test_planner)
sudo -u nobody -g atlas-noca-link /usr/bin/python3 -I -B - <agent/check_terminal.py
sudo -u nobody -g atlas-noca-client /usr/bin/python3 -I -B - 0 --cancel <agent/benchmark.py
sudo -u nobody -g atlas-noca-client /usr/bin/python3 -I -B - 0 <agent/benchmark.py
```

With no active remote sessions, use `sudo bash agent/deploy-api.sh ../atlas-dot` for the first API upgrade. It verifies a private backup of the previous executable and encrypted service state, adds only the queue group and restarts the API. A failed health check restores the old executable. For a later manual rollback, restore the executable from that backup, remove only the agent.conf drop-in, reload systemd and restart atlas-dot. Preserve the current state directory. Disable the agent socket and stop the agent service when unused.

The runtime installer refuses to overwrite an existing installation. For adapter-only changes, rerun install-worker.sh with the worker idle and restart atlas-dot-agent.service. Re-run the checks before accepting new tasks.

## Measurements on a Raspberry Pi 4, 21 December 2026

These are wall times at the private job socket. The client polls every 200 ms in the benchmark and every three seconds in Meridian. Network time between the Mac and Pi is excluded. The live figures are individual checked runs with the existing hosted GPT-OSS 120B account. They include provider waits and do not measure local inference or Nemotron.

| Check | Result | Scope |
| --- | ---: | --- |
| New terminal to first output | 1.634 s | Median of five fresh sessions after bytecode compilation |
| Two additional commands | 228 ms | Median total for writing, sorting, reading and adding two rows in each session |
| Two-step pipeline with scripted responses | 2.744 s | Median of five warm runs with real NOCA and private shells, no remote inference |
| Live word frequency | 3.917 s | Warm worker, one shell command, four requests, 5,564 tokens |
| Live dependent steps | 32.254 s | Cold worker, two commands, six requests, 10,767 tokens |
| Cancel during submission | 390 ms | One warm broker run, includes the foreign-owner lookup |

The dependent steps check wrote 17, 23 and 29 to a task file, then read them in another step and checked for 11,339. Both live measurements above completed with zero rate-limit responses. The cold job got a receipt in 515 ms. The planner service peaked at about 108 MiB in this run, excluding the separate terminal service. In an earlier five-session run before precompilation, first output took a median 3.108 s and the two commands took 112 ms. The measurements vary with CPU scheduling and available provider capacity. Earlier integration runs had provider rejections, rate limits and a summary missing the expected answer. The numerical checks reject a successful status alone.

To measure the local pipeline with scripted model turns, run from the staging directory with the installed worker idle.

```sh
sudo -u nobody -g atlas-noca-link /opt/atlas-noca/venv/bin/python -I -B - <agent/benchmark_offline.py
```

The live benchmark consumes the configured provider quota. Indices 0 through 3 select arithmetic, CSV, word count and dependent steps. Use `benchmark.py` as in the provisioning example, changing the index before input redirection. Each run uses a random owner digest, verifies that a different owner cannot read its result and checks the expected answer without printing task content. The offline benchmark uses an in-process mock transport and no live credential. None of these scripts reads a browser profile.
