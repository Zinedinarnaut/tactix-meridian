# Zero projects

A Zero project keeps a small AArch64 byte image, a description of what it should do, and exact examples of the results it must produce. Each successful edit has an authenticated receipt. The [bounded interpreter](PROGRAM.md) handles every run. Images stay data, with no host execution or access to Meridian profiles, MEN configuration or network services.

## Try the edit loop

With `atlas-zero` on your path, use a fresh working directory. The built-in example returns the input length in bytes.

```sh
first="$(atlas-zero project init demo)"
atlas-zero project observe demo
atlas-zero project test demo
atlas-zero project run demo 0000ff 2
second="$(atlas-zero project edit demo "$first" 0 20000091 e00301aa)"
atlas-zero project history demo
atlas-zero project rollback demo "$second" "$first"
atlas-zero project history demo
```

The run prints `3`. The edit changes `add x0, x1, #0` to the equivalent register move. The verifier checks both instructions and reruns all three examples. Each successful `init`, `edit` and `rollback` prints a single revision ID. History shows the newest revision first. Each row contains the revision ID, the image digest and the revision restored by a rollback, or `-`. After the rollback, the original and newest rows have matching image digests and distinct revision IDs.

## Create a custom project

This example uses the byte sum from [PROGRAM.md](PROGRAM.md). Run it in a fresh directory.

```sh
printf '%s\n' 'Return the sum of the unsigned input bytes.' > sum.md
cat > public.json <<'JSON'
{
  "cases": [
    {"name":"empty","stdin_hex":"","stdout":"0\n","exit":0,"limits":{"max_steps":4}},
    {"name":"three bytes","stdin_hex":"0102ff","stdout":"258\n","exit":0,"limits":{"max_steps":19}}
  ]
}
JSON
image=030080d2c10000b4046862386300048b420400915f0001eb83ffff54e00303aac0035fd6
atlas-zero project init sum "$image" sum.md public.json
atlas-zero project run sum 0102ff
```

Append `--regression FILE` and/or `--held-out FILE` at initialization for additional suites. Each follows the same format.

- Intent must be nonempty UTF-8 up to 16 KiB. Each suite has 1–64 literal cases and a 256 KiB limit. Case names must be unique within the suite, with 1–128 bytes.
- Use even-length hex digits only for `stdin_hex`, up to 4096 decoded bytes. The expected `stdout` is the unsigned decimal result with one newline. The only successful `exit` is zero.
- Each case has a budget of 1–65,536 interpreted instructions, including `ret`. The optional last argument to `run` sets this budget and defaults to 65,536.
- Approval only covers these examples and the interpreter's constraints. To change acceptance criteria, initialize a new project. Changing the imported source files has no effect on saved copies.

## Editing and storage

Run `atlas-zero project help` for the full syntax. `observe` reports the revision, image digest, `main` range and disassembly. An edit supplies the observed revision, decimal byte offset, expected bytes and replacement. One edit can replace one changed, equal-length span, aligned to whole 4-byte words. The image length stays fixed at 4–128 bytes. If the project is busy or the base is stale, observe the current image again before editing.

Initialization requires a new project directory with an existing parent. Use paths without symlinks, dot components or trailing slashes. The evaluator uses `$HOME/.atlas-zero` by default. Set `ATLAS_ZERO_HOME` to a separate absolute path for an isolated evaluator. Both directories are owner-only. Keep the same paths when restoring from backup.

- `project.json` records the target, ABI, range and SHA-256 digests of the acceptance criteria. The project contains `intent.md`, `tests/public.json` and, if supplied, `tests/regression.json`.
- The evaluator keeps the random project key and any held-out suite outside the project. Protect the original held-out file too. The CLI only reports an aggregate held-out result.
- `revisions/<id>/` holds immutable `app` bytes and an HMAC-SHA256 authenticated `receipt.json`. The revision ID hashes the canonical receipt. Its fields bind the image, project, parent and test counts. Each key is bound to the project path.
- Writers lock the project directory, verify and stage a complete snapshot, recheck the base, then atomically replace the authenticated `current.json` pointer. History and rollback verify the ancestor chain. Rollback retests the target and appends a revision. A project holds at most 4096 generations.

The trust boundary is the local account. Anyone who can access the evaluator can read its cases or keys. Restoring an older valid pointer and its files can replay older state. Back up the evaluator securely alongside a separate backup of the project.

This workflow adapts the CLI, project, host runner, receipt and store modules of [Vercel Labs zerolang](https://github.com/vercel-labs/zerolang/tree/02fe89970ffa63fda55ab255afe9c7d84c7cb7dc/src) for Meridian's fixed-range AArch64 interpreter. See [NOTICE](NOTICE) and [LICENSE](LICENSE).
