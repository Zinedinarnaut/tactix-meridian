# Private Tor protocol lab

This opt-in experiment runs the Tor Project's [Chutney](https://research.torproject.org/tools/) with an [upstream no-exit topology](https://gitlab.torproject.org/tpo/core/chutney/-/blob/379b689e3b6cea2b43cb451c116c3c7b79a0e5c8/lib/chutney/data/networks/hs-v3-min). Four authorities vote on the private directory and act as relays. Three other relays, one client and one v3 onion service bring the total to nine Tor processes. Chutney verifies a 32 KiB transfer from the client to the temporary onion service.

All nine processes share one computer and one operator. This provides **no anonymity**. No connections to the public Tor network, internet exit, browser routing, system proxy changes, Atlas account or user profile are involved. This directory is outside Atlas's build, update and startup paths.

## Inspect without starting Tor

From the repository root, Python 3.9 or later can print the plan and run the offline tests.

```sh
python3 -B Research/TorLab/lab.py
python3 -B -m unittest discover -s Research/TorLab -v
```

With the pinned Chutney package installed in a disposable Python 3.12 environment, `python3 Research/TorLab/lab.py --check` also generates and checks the actual network metadata. The container build performs this check.

## Run the isolated test

The build needs internet access to fetch the Python base image, Debian's Tor tools, the pinned Chutney commit and its Python dependencies. Build from this subdirectory only. Docker must support Linux containers and BuildKit.

```sh
docker build -t atlas-tor-lab:local Research/TorLab
docker run --rm --init --pull=never --network=none --read-only \
  --cap-drop=ALL --security-opt=no-new-privileges \
  --tmpfs=/tmp:rw,nosuid,nodev,noexec,size=256m,mode=1777 \
  atlas-tor-lab:local --run
```

[Docker's none network](https://docs.docker.com/engine/network/drivers/none/) provides only the container's loopback interface. No ports are published. No host volumes are mounted. The harness refuses extra network interfaces or a different runtime UID. It validates Chutney's topology hash and generated role configuration before bootstrap, checks nine distinct Tor processes and private directory settings, then uses [Chutney's transfer test](https://gitlab.torproject.org/tpo/core/chutney/-/blob/379b689e3b6cea2b43cb451c116c3c7b79a0e5c8/lib/chutney/network_tests/verify.py). Only the onion-service path exists.

A successful run exits with status zero after the transfer, a second process check and shutdown. Bootstrap and verification timeouts trigger cleanup. Temporary keys and logs stay in the container's memory-backed directory, which disappears when the container exits. A failed check must be investigated without enabling external networking.

## Verification record

On the development Mac, the dry run, offline tests and pinned Chutney metadata check passed. The live command refused to start on macOS as intended. Docker and the Tor binaries were unavailable there, so the image build, relay consensus and onion transfer still need a live container test.
