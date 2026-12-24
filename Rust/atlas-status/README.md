# Meridian status checks

The [socket](atlas-status.socket) starts one [service](atlas-status@.service) per sample. It returns Redis `PING` and PostgreSQL `SELECT 1` timings over `/run/atlas-status.sock`. Only members of the `atlas-status` group should have access. The optional [MEN drop-in](men-status.conf) grants the gateway access and enables the check.

## Private configuration

The supplied unit loads `/etc/atlas-accounts/data-services.json` as the systemd credential `data-services.json`. Check for an existing file before provisioning. To use separate monitoring credentials, copy [data-services.json.example](data-services.json.example) to a new root-owned file such as `/etc/atlas-status/data-services.json` with mode `0600`. Replace the password placeholders with URL-encoded credentials in that private file. Both URLs must use `127.0.0.1` without queries or fragments. The monitoring roles need no access to account tables or Redis keys.

For that separate file, add a drop-in to `atlas-status@.service` and reload systemd. The empty assignment clears the original credential source.

```ini
[Service]
LoadCredential=
LoadCredential=data-services.json:/etc/atlas-status/data-services.json
```

Run `cargo test --locked` to validate the example URLs and timing logic without connecting to a database.
