# Sydney and Melbourne MEN gateways

## Deployment plan

Keep the existing Pi pairing. Add two independent choices for new connections on all four [MEN lanes](MEN.md#design). A connection goes through one gateway. The Pi can still win, so sites may see the home IP. Both proposed VPSs share one provider.

| Gateway | Location | Role |
| --- | --- | --- |
| Existing Pi | Home | Keep existing credentials and route |
| `vultr-syd` | Sydney | New private gateway on a separate VPS |
| `vultr-mel` | Melbourne | New private gateway on a separate VPS |

The proposed [Vultr plan](https://agent.vultr.com/) is `vc2-1c-1gb` with one vCPU, 1 GB RAM, 25 GB disk and IPv4. On 15 December 2026 the [plan listing](https://api.vultr.com/v2/plans?type=vc2) quoted US$5 per server per month. Check both regions, taxes, [bandwidth charges](https://docs.vultr.com/support/platform/billing/what-is-the-bandwidth-overage-rate) and the account's credit balance and expiry before ordering. The estimate excludes promotional credit.

## Prepare offline

The scripts here never create Vultr resources. From the repository root, with the locked MEN dependencies in the local Cargo cache and a local build of Meridian for Mac, run

```sh
python3 -B script/men/test_stage.py
python3 -B script/men/package.py .private/men-release
(cd .private/men-release && shasum -a 256 -c SHA256SUMS)
```

The [packager](../script/men/package.py) requires a new or empty destination. Its archive contains the gateway sources, Zero library, locked Rust dependencies, Linux service and [installer](../script/men/install-gateway.sh). It excludes live credentials and routes. Rebuild it if any of those sources change.

## Once the hosts exist

1. Use two fresh Debian hosts with systemd, IPv4 egress and administrative access over verified SSH. Join the Mac and both hosts to the same private Tailscale network. Use each device's [assigned IPv4 address](https://tailscale.com/docs/reference/reserved-ip-addresses). Keep UDP 48520–48523 closed to the public internet. No Funnel or exit-node configuration is needed.
2. Limit access to those UDP ports to the Mac in the tailnet policy. Check existing [grants](https://tailscale.com/docs/features/access-control/grants/grants-explained) for broader access. Preserve administrative access separately. The installer also adds a host filter for this Mac. If the Mac's Tailscale IP changes, update the filter and policy before resuming traffic.
3. On each host, use a fresh directory and verify the source archive against the Mac's SHA-256 over a trusted channel. Install a stable Rust toolchain compatible with the lockfile (tested with 1.98), a C compiler, iproute2, OpenSSL and nftables. As a regular user, build once with limited concurrency. Cargo must run from the extraction directory so it sees `.cargo/config.toml`.

```sh
sha256sum -c SHA256SUMS
tar xzf men-gateway-src.tar.gz
cargo test --manifest-path atlas-men/Cargo.toml --release --locked --offline -j 1
cargo build --manifest-path atlas-men/Cargo.toml --release --locked --offline -j 1
```

If memory runs low during compilation, build on a compatible Debian system with the same architecture and verify the binary digest on transfer. The service's 320 MiB memory cap applies to the running gateway.

## Pair and verify before switching

On the Mac, set `MAC_IP`, `SYD_IP` and `MEL_IP` to the three verified Tailscale IPv4 addresses. Run from the repository root. This [staging step](../script/men/stage.py) needs a new private output directory. It reads the current route file and leaves it in place.

```sh
umask 077
root="$HOME/Library/Application Support/Atlas MEN"
proposal="$root/proposal-vultr"
python3 -B script/men/stage.py "$proposal" --client "$root/client" \
  --mac "$MAC_IP" --syd "$SYD_IP" --mel "$MEL_IP"
bash script/men/install-gateway.sh --check "$proposal/syd/gateway" "$SYD_IP" "$MAC_IP"
bash script/men/install-gateway.sh --check "$proposal/mel/gateway" "$MEL_IP" "$MAC_IP"
```

Send only the corresponding `syd/gateway/` or `mel/gateway/` directory to each server via a host-verified channel. Keep the two `client/` directories and the proposal on the Mac. Use mode 0700 for each directory and 0600 for its files. On each server, from its build directory, set `SERVER_IP` to its assigned address and `MAC_IP` to the Mac's address. Put the server's credentials in a temporary root-only directory such as `/run/men-pair`.

```sh
sudo bash install-gateway.sh --check /run/men-pair "$SERVER_IP" "$MAC_IP"
sudo bash install-gateway.sh /run/men-pair "$SERVER_IP" "$MAC_IP"
```

The installer is for a fresh host and refuses existing installations. After installation, verify the service after reboot, the four private listeners and the source restriction. Check the host filter again after any firewall reload. Remove the temporary credential copies after verifying installation.

## Cutover and rollback

- For each staged `client/`, launch a temporary Mac MEN helper using that directory alone, a fresh private `--state` path and an open stdin pipe. Test HTTPS with certificate validation on all four loopback proxy ports and verify local targets are refused. Close the pipe to stop the helper. Test loss and recovery on a disposable client before switching.
- Stop if either gateway fails or if `cmp "$proposal/routes.previous.json" "$root/client/routes.json"` fails. Make a verified backup of the browser profile, session and MEN client directory with Meridian closed. Preserve `client/zero` and every existing pairing.
- Install each staged client directory under the matching new name `client/vultr-syd` or `client/vultr-mel` without overwriting anything. Atomically rename a mode-0600 copy of `routes.next.json` into `client/routes.json` on the same filesystem. Restart Meridian, verify saved tabs and check `/men status` for three peers and growing observations. The new route set starts with default weights.
- To revert, close Meridian and atomically restore the byte-exact `routes.previous.json`. Restart and verify the original peer count and revision. The route file's exact bytes select its tuning history. Removing a route leaves any paid VPS running.
