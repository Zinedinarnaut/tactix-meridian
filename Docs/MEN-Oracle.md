# Oracle Linux gateway for MEN

Meridian can connect directly to a paired Oracle Linux 9 VM. OCI maps the public IPv4 address to the private address on the VM's primary network interface. Only the client dials a public address. The gateway process must still bind privately. This path needs no Tailscale account, VPN or exit node.

## Network

1. In the Oracle Cloud console, match the instance name, region, public IP and primary private IP. Use a dedicated public subnet. Inspect all of its security lists and the VM's network security groups. Their allow rules combine.
2. Restrict SSH (TCP 22) to the administrator's current public IPv4 address with a `/32` suffix before enabling internet routing. Attach a network security group to just the intended VNIC. Allow stateful inbound UDP **48520–48523** from the Mac's public IPv4 address with a `/32` suffix. Leave source ports unrestricted. Never create an all-source MEN rule.
3. Check the VCN has an internet gateway and the subnet has a `0.0.0.0/0` route to it. Confirm access to DNS and outbound HTTP and HTTPS. See [OCI network troubleshooting](https://docs.oracle.com/en-us/iaas/Content/Compute/Tasks/troubleshooting-ssh-connection.htm).
4. Verify the ED25519 SSH host fingerprint against the instance's [boot log](https://docs.oracle.com/en-us/iaas/Content/Compute/Tasks/displayingconsole.htm) before connecting as `opc`. Keep the private SSH key on the Mac. The gateway only needs the new MEN gateway identity files.

## Stage one VM

Use a new label for each VM. Set `HOME_PUBLIC_IP` and `VM_PUBLIC_IP` to addresses without prefixes. Use `VM_PRIVATE_IP` for the assigned private address. Run from the repository root on the Mac with the locked dependencies cached.

```sh
umask 077
root="$HOME/Library/Application Support/Atlas MEN"
label=oracle-syd
proposal="$root/proposal-$label"
helper="$PWD/Rust/atlas-men/target/release/atlas-men"
cargo build --release --offline --locked --manifest-path Rust/atlas-men/Cargo.toml
python3 -B script/men/test_stage.py
python3 -B script/men/stage.py "$proposal" --client "$root/client" --helper "$helper" \
  --direct --oracle "$VM_PUBLIC_IP" --mac "$HOME_PUBLIC_IP" --name "$label"
bash script/men/install-gateway.sh --direct --check "$proposal/$label/gateway" "$VM_PRIVATE_IP" "$HOME_PUBLIC_IP"
python3 -B script/men/package.py ".private/$label-bundle"
```

`pair-direct` and the explicit `"direct":true` route flag allow a public IPv4 destination on the fixed MEN port range. The regular `pair` and `gateway` commands keep their private address checks. No gateway or client credentials are bundled with the source.

## Build and install on the VM

Transfer the source archive over verified SSH to a new private build directory. Compare its SHA-256 with the Mac copy. As the regular user, use Rust 1.98, GCC and a single build job. The installer also uses Bash, systemd, iproute, nftables, OpenSSL, policycoreutils and the active firewalld zone. Keep SELinux enforcing.

```sh
umask 077
tar xzf men-gateway-src.tar.gz
cargo test --release --locked --offline -j1 --manifest-path atlas-men/Cargo.toml
cargo build --release --locked --offline -j1 --manifest-path atlas-men/Cargo.toml
```

Transfer only the new `gateway/` directory's twelve files to a fresh, root-only directory under `/run` using the verified SSH connection. Use 0700 for the directory and 0600 for files. Set `PAIR_DIR`, `VM_PRIVATE_IP` and `HOME_PUBLIC_IP` on the VM. From the verified build directory run

```sh
sudo bash install-gateway.sh --direct --check "$PAIR_DIR" "$VM_PRIVATE_IP" "$HOME_PUBLIC_IP"
sudo bash install-gateway.sh --direct "$PAIR_DIR" "$VM_PRIVATE_IP" "$HOME_PUBLIC_IP"
sudo systemctl is-enabled atlas-men
sudo systemctl is-active atlas-men
sudo nft list chain inet atlas_men input
sudo ss -H4lunp 'sport >= :48520 and sport <= :48523'
```

The installer refuses an existing installation. Verify the rich rule in both runtime and permanent firewalld settings. Remove the temporary gateway credential copies after checking the installed files. Never upload the client folder or the route proposal.

## Test and switch

On the Mac run the following with an updated helper. The test uses a disposable copy of the new client. It contacts `checkip.amazonaws.com` through each proxy and checks the returned IP. It also checks that each proxy refuses loopback, private and metadata destinations.

```sh
python3 -B script/men/check_lanes.py --client "$proposal/$label/client" \
  --helper "$helper" --expected-ip "$VM_PUBLIC_IP"
cmp "$proposal/routes.previous.json" "$root/client/routes.json"
```

Stop on any failure. Before switching, close Meridian cleanly, verify backups of the profile and MEN client, then repeat the byte comparison. Install a Meridian build with direct-peer support. Copy the staged client as a **new** folder under `client/$label` and atomically replace `client/routes.json` with a mode-0600 copy of `routes.next.json`. Keep all existing credentials and tuning history. Leave the MEN switch in its previous state. Check the peer count using the installed helper's `inspect` command. To roll back, close Meridian and restore the exact previous route bytes before using an older helper.

The home gateway remains eligible. Each new stream selects one gateway, so a website may see either public IP when MEN is on. A change to the home public IP requires updating the SSH source, OCI UDP rule, firewalld rich rule and `/etc/atlas-men/input.nft`. Verify the new administrator access before removing the old SSH source. Restart the gateway and repeat the checks. Removing a pairing does not stop the VM or its billing.

## Pin the exit through a LAN relay

Use this mode to keep the home connection out of the list of eligible exits. Start with the paired home and cloud gateways described above. The Mac needs its existing Sydney client credentials. The Pi receives **no** Sydney credentials. The Oracle listener, its private binding, firewall and home-IP allowlist all stay the same.

```mermaid
flowchart LR
    A[Mac · four MEN lanes] -->|UDP 48524–48527| P[Pi · fixed relay]
    P -->|UDP 48520–48523| S[Sydney · authenticated exit]
    S -->|DNS and public connections| W[Websites and APIs]
```

Each Mac lane uses a separate mutually authenticated QUIC connection to Sydney. The [Rust relay](../Rust/atlas-men/src/relay.rs) only forwards datagrams between the allowed LAN client and one fixed public peer per lane. Each Mac source port keeps a separate upstream socket so overlapping clients cannot exchange replies. Inactive mappings expire. The Pi can observe endpoints, timing and traffic volume. The destination and payload travel inside the Mac-to-Sydney connection. Sydney sees the home public IP and the requested destinations. HTTPS remains end-to-end to the website. The Pi's independent hosted browser and scheduler are outside the four Mac lanes.

### Install and verify

1. Use stable LAN addresses for the Pi and Mac. Prepare the source bundle with `python3 -B script/men/package.py` and an empty output folder. Transfer the archive over verified SSH, check its SHA-256, then extract into a **new directory** and build and test on the Pi as in the offline build above. The bundle normalises timestamps for reproducibility. Unpacking it over a previous build can cause Cargo to reuse an older binary. Keep the current Mac configuration while testing.
2. From the extracted folder on the Pi run the following with the Pi and Mac private IPv4 addresses and the public IPv4 of the **already paired** exit. The installer starts a dedicated service, restricted to the two remote addresses. It refuses to overwrite an existing service. No router port forwarding, OS-wide routing changes or new internet-facing firewall rules are needed.

```sh
sudo bash install-relay.sh "$PI_LAN_IP" "$MAC_LAN_IP" "$VM_PUBLIC_IP"
sudo systemctl is-active atlas-men-relay.service
```

3. On the Mac, use a fresh proposal folder. The check makes one HTTPS IP lookup through each lane and refuses to prepare a switch unless all four return the exact exit IP and deny local, private and metadata requests.

```sh
umask 077
root="$HOME/Library/Application Support/Atlas MEN"
proposal="$root/proposal-pinned"
python3 -B script/men/chain.py --client "$root/client" --relay "$PI_LAN_IP" \
    --pair oracle-syd --output "$proposal"
```

4. On the Pi, enable the tested service with `sudo systemctl enable atlas-men-relay.service`. On the Mac, quit Meridian cleanly and verify a closed-profile backup, including the MEN client. Compare the current routes byte for byte with the tested originals. Only replace the routes file. Keep both pairing directories and tuning history.

```sh
set -eu
cmp "$proposal/routes.previous.json" "$root/client/routes.json"
tmp=$(mktemp "$root/client/.pinned.XXXXXXXX")
cat "$proposal/routes.next.json" > "$tmp"
chmod 600 "$tmp"
mv "$tmp" "$root/client/routes.json"
```

5. Reopen Meridian with MEN on. The helper should report one peer, even though traffic passes through two machines. Repeat the chain check without `--output` and verify the running browser's public IP. If the Pi or Sydney is unavailable, requests should fail. Never add the home or direct cloud route as a fallback. The stock staging tool refuses to append peers to this configuration.

If the Mac changes LAN addresses, update both the relay's `MEN_CLIENT` and its systemd address allowlist. A change of the Pi's LAN address requires updating the relay's bind address and the sole Mac peer. A new home public IP requires updating both Oracle firewall layers. Test from an isolated client before reactivation. If a check fails, preserve the single route and fix the affected hop. Restoring the previous multi-peer file deliberately re-enables the possibility of home egress.
