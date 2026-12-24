# Dot model comparison

[Interactive report](../../../Docs/Verification/DotNemotronM4.html) · [Chat timings](2026-12-21.csv) · [Terminal attempts](2026-12-21-agent.csv)

The chat benchmark sends six self-contained synthetic requests to each model. There is no Meridian launch, profile access, search, user history or production setting change. MLX loads the local checkpoint once per run. Both clients stream, starting the request clock before tokenization or HTTP submission. The first visible answer excludes hidden reasoning. The total includes generation to the end of the response. Loading and import times are separate. The provider client uses the Pi's connection to the service, including network latency. It does not include the Meridian UI or the trip between the Pi and Mac.

A pass requires a normal completion and the task's exact JSON, text or formatting checks. This is a small deterministic test of instruction following. The three-bullet task checks explicit facts and layout, not subjective writing quality. One sample per prompt and configuration does not establish general reliability. The two tokenizers count different units. The tokens column represents each engine's own generated tokens, including reasoning where reported. MLX's peak is a running GPU allocator measurement, not total system memory.

## Local runs

Use Python 3.12 on an Apple Silicon Mac with Metal. Run these commands from this directory. If the model is already present, point `work` to its parent and skip setup. The [OptiQ checkpoint](https://huggingface.co/mlx-community/NVIDIA-Nemotron-3-Nano-4B-OptiQ-4bit/tree/39743a393a81bf737f3bcdbc65cb3ae26223b65a) uses mixed precision. The downloader pins the revision, checks the weights and omits remote Python files. Both runs work offline after setup.

```sh
work=$(mktemp -d)
python3.12 -m venv "$work/.env"
"$work/.env/bin/python" -m pip install --only-binary=:all: -r requirements.txt
"$work/.env/bin/python" fetch.py "$work/model"
"$work/.env/bin/python" -B compare.py --local "$work/model"
"$work/.env/bin/python" -B compare.py --local "$work/model" --thinking
```

To try your own prompts, run `"$work/.env/bin/python" -B try_local.py "$work/model"`. Each prompt is independent. Add `--direct` for faster replies without reasoning. This local test does not send prompts to Dot or run tools. The terminal can retain visible text in its scrollback.

## Hosted reference

Dot uses [GPT-OSS 120B](../../../Sources/Atlas/Assistant/GroqAssistantClient.swift) for standard hosted chat. [Adaptive routing](../../../Rust/atlas-core/src/request.rs) can change effort levels or request a faster model. This benchmark fixes medium effort for every prompt, including the long one. The terminal planner uses low effort. The test requests at most six completions and skips subsequent cases when the provider reports eight or fewer daily requests remaining. It never prints an API key, provider payload or model answer. Rerunning uses provider quota.

On the configured Pi, run from a directory containing compare.py. This transient service uses the encrypted service credential without passing its value through the shell.

```sh
sudo systemd-run --quiet --pipe --wait --collect -p DynamicUser=yes \\
  -p PrivateTmp=yes -p ProtectSystem=strict -p ProtectHome=yes -p NoNewPrivileges=yes \\
  -p RuntimeMaxSec=165 -p LimitCORE=0 \\
  -p LoadCredentialEncrypted=groq:/etc/atlas-dot/groq.cred \\
  /usr/bin/python3 -I -B - --hosted <compare.py
```

## Separate agent trial

The [Pi planner](../../../Rust/atlas-dot/agent/README.md) makes multiple requests and needs a working terminal. The manual evaluation uses the installed planner in an isolated process. `pi_trial.py` accepts only an existing test number from the worker's benchmark.py, using an empty temporary state directory and a dummy credential. The application transport is replaced by an in-process adapter. Each model request travels as a schema and messages over private SSH pipes to `mlx_actions.py` on the Mac. The Mac returns a real constrained MLX generation. The Pi still validates every call, runs its own disposable terminal, evaluates evidence and checks the expected answer. The local model has no provider rate limit, so only the hosted usage pacer is bypassed. A successful command alone does not pass a task.

For a controlled replay, stage pi_trial.py and [benchmark.py](../../../Rust/atlas-dot/agent/benchmark.py) together under a root-owned read-only runtime directory. Use private named pipes in a separate temporary directory accessible only to the SSH operator. Connect the worker's standard output to the Mac process's standard input and vice versa through two SSH streams. Keep diagnostic output on standard error. Run `"$work/.env/bin/python" -B mlx_actions.py "$work/model"` on the Mac. Use a fresh worker process per trial. The commands below assume the installed runtime and a provisioned private pipe pair with its peer already starting.

```sh
sudo systemd-run --quiet --pipe --wait --collect -p DynamicUser=yes \\
  -p SupplementaryGroups=atlas-noca-link -p PrivateTmp=yes -p ProtectSystem=strict \\
  -p ProtectHome=yes -p NoNewPrivileges=yes -p PrivateNetwork=yes \\
  -p RestrictAddressFamilies=AF_UNIX -p RuntimeMaxSec=255 -p MemoryMax=512M -p LimitCORE=0 \\
  /opt/atlas-noca/venv/bin/python -I -B "$runtime/pi_trial.py" 2 <reply.pipe >request.pipe
```

Trial 2 counts words in a file. Trial 3 requires two steps, writing and checking three rows before multiplying them in Python. The assessment schema constrains reference lists to available observations and requirements. The model chooses the outcomes and supporting citations. The terminal never runs on the Mac. There is no listening network service.

The local planner test uses greedy generation and a limit of 1,536 tokens per call. Add `--thinking` to the Mac command for reasoning. The adapter marks replayed assistant actions with the template's empty reasoning block. Use `--thinking --plain-history` for the initial history format. Only visible, parseable actions can reach the planner. An invalid response fails the request and leaves the next attempt to the planner. The test limits the whole job to 230 seconds. The mock HTTP transport does not enforce the hosted client's per-request network timeout.

Local task timings run from the start of the planner through the independent result check, including SSH and any model initialization still pending at the first request. The [earlier hosted results](../../../Rust/atlas-dot/agent/README.md) include broker scheduling, provider quota waits and polling. Those figures are successful examples with different starting conditions. Avoid using them to calculate a speed ratio.

Run `python3 -B -m unittest test_compare` from this folder for the offline scoring and report checks.

## Two-turn conversation test

[Three fictional scenarios](dialog_cases.py) cover casual chat, updating an invitation and handling a question about an unavailable previous conversation. Each scenario starts fresh with no stored memories. Only a completed visible reply is passed back on the second turn. No real Meridian session or tool is involved. The rubrics are for reading the results and never enter the prompts.

Use the local Python environment and 4B download from above. These commands save just the fictional replies and timings.

```sh
"$work/.env/bin/python" -B dialog.py "$work/model" > "$work/chat4.jsonl"
"$work/.env/bin/python" -B dialog.py "$work/model" --thinking > "$work/chat4think.jsonl"
```

On the RTX 5060 Ti PC use Python 3.12 or later, a Vulkan build of [llama.cpp](https://github.com/ggml-org/llama.cpp/releases/tag/b13562) and [Nano 9B v2 Q8_0](https://huggingface.co/bartowski/nvidia_NVIDIA-Nemotron-Nano-9B-v2-GGUF/tree/b2daccafb3d123ea94653720a0db1f5db9c698ff). Run the comparison locally with the existing files.

```sh
python3 -B llama_dialog.py --server ./engine/llama-server --model ./nvidia_NVIDIA-Nemotron-Nano-9B-v2-Q8_0.gguf --output ./results --chat
```

The runner requires full layer offload to the named GPU. It uses a loopback-only server for this run, closes it on normal exit, and writes the synthetic logs before starting the optional interactive chat. Press Enter on an empty line to quit. The interactive session keeps only a short recent history and is excluded from the report.

Copy `chat9.jsonl` and `chat9think.jsonl` into the directory holding the 4B logs. Run `python3 -B dialog_report.py "$work" comparison.html` to view all four sets offline. Timings include the local client and runtime. These configurations differ in model generation, precision, device and engine. A comparison of these setups cannot isolate GPU performance.

For a separate 4-bit Mac experiment, `fetch.py --model 9b` selects the [Nano 9B v2 MLX checkpoint](https://huggingface.co/mlx-community/NVIDIA-Nemotron-Nano-9B-v2-4bits). Pass the resulting directory to `dialog.py` or `try_local.py --chat --direct`. The Nano v2 template reads a directive in the user message and Nemotron 3 uses a template option. The adapter checks the actual generation prefix to decide when the visible answer begins.
