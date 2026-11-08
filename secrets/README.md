# Local secrets

This directory holds local Docker secrets. `*.txt` and `tls/` are ignored by git.

Generate them before starting Compose:

```bash
bash scripts/init-secrets.sh
```

Files:

- `mysql_root_password.txt` — MySQL root password
- `mysql_password.txt` — application DB user password
- `redis_password.txt` — Redis `requirepass`, also injected as `spring.data.redis.password`
- `jwt_secret.txt` — JWT signing secret (at least 32 bytes)
- `admin_password.txt` — admin password for the **host** stack (IDE / `mvn spring-boot:run` against
  the local MySQL, `scripts/idea-env.sh`, `scripts/setup-host-db.sh`)
- `admin_password.container.txt` — admin password for the **Compose** stack
  (`docker-compose.yml` mounts it as `seatflow_admin_password`; `scripts/up-demo.sh`,
  `scripts/smoke-container.sh` and `scripts/seed-demo.sh` read and rotate this one)

Rotation note for the two admin password files (V2.4, split per stack in V2.7):

- The seeded admin is created with "must change password on first login". Whoever logs in first
  has to set a new password through the console (`/change-password`), and after that **the file no
  longer holds the working password**.
- `scripts/smoke-container.sh` and `scripts/seed-demo.sh` share `scripts/lib-admin-auth.sh`, which
  completes that forced change automatically and **rewrites the file for the stack it is driving**
  (derived from the previous value, so it stays recoverable). Run either script once after a fresh
  seed and that file is again the source of truth for that stack's current password.
- The split exists because one file cannot describe two databases: before V2.7 the container
  scripts rotated `admin_password.txt`, which is also the credential the host IDE run reads, so
  whichever stack ran last silently broke the other one's documented login.
- If you change an admin password yourself in the console, update **that stack's** file, or export
  `ADMIN_PASSWORD` for a single run. `ADMIN_PASSWORD` overrides the file but says nothing about
  which database it belongs to, so set it only when you know which stack you are driving.
- Editing either file never changes an existing admin's password: seeding only happens when the
  account row is missing. Use the console's reset-password action for accounts that already exist.

Rotate all secrets with `FORCE=1 bash scripts/init-secrets.sh` while the stack is stopped, then update the DB/admin credentials as documented in README. `scripts/check-secrets.sh` additionally fails when Compose references an admin password file that is missing, tracked by git, or not the `.container` one.

## TLS (`secrets/tls/`, ignored)

Do not hand-roll these files. `bash scripts/gen-tls.sh` creates them:

- `ca-key.pem`, `ca.pem` — a local CA (730 days) that only ever signs this project's leaf
- `privkey.pem`, `fullchain.pem` — the server certificate nginx mounts (397 days, leaf first then
  the CA), with `subjectAltName = DNS:localhost, DNS:host.docker.internal, IP:127.0.0.1,`
  `IP:0:0:0:0:0:0:0:1` (the IPv6 loopback has to be spelled out — `IP:::1` makes OpenSSL 3.5 fail)
- `archive/` — whatever a previous step moved aside (e.g. `expired-2026-11-08`, the leaf that
  shipped with a one-day validity and no SAN and made the admin page unopenable)

The script is idempotent: it reissues only when the leaf is missing, has no SAN, does not chain to
`ca.pem`, or is inside the 30-day renewal floor. `--check` judges without writing, `--force` reissues
now. After a reissue the **admin container has to be recreated** — a single-file bind mount keeps the
inode it opened at create time, so `up -d` alone leaves the old certificate published.

```bash
bash scripts/gen-tls.sh
bash scripts/up-demo.sh          # recreates admin when the leaf changed, then verifies the handshake
bash scripts/check-tls.sh        # 0 = a browser would accept it, 1 = broken, 2 = stack not up
```

A browser will still warn about an unknown root until the CA is trusted on that machine, once:

```
certutil -user -addstore -f secrets\tls\ca.pem
certutil -user -delstore ROOT "SeatFlow Local CA"     # to undo
```

For a real deployment, drop the domain certificate in as `fullchain.pem` + `privkey.pem`, replace
`server_name _` in `web-admin/nginx-tls.conf` with the domain, and keep `check-tls.sh` pointed at it.

```bash
docker compose -f docker-compose.yml -f docker-compose.tls.yml up -d --build
```

The overlay keeps only `8081` exposed and serves HTTPS on it.
