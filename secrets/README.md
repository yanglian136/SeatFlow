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
- `admin_password.txt` — password used when seeding a new admin account

Rotation note for `admin_password.txt` (V2.4):

- The seeded admin is created with "must change password on first login". Whoever logs in first
  has to set a new password through the console (`/change-password`), and after that **this file no
  longer holds the working password**.
- `scripts/smoke-container.sh` and `scripts/seed-demo.sh` share `scripts/lib-admin-auth.sh`, which
  completes that forced change automatically and **rewrites this file** with the rotated password
  (derived from the previous value, so it stays recoverable). Run either script once after a fresh
  seed and the file is again the source of truth for the current password.
- If you change the admin password yourself in the console, update this file (or export
  `ADMIN_PASSWORD`) before running those scripts, otherwise the admin login fails with an explicit
  `admin-auth:` message instead of silently misbehaving.
- Editing this file never changes an existing admin's password: seeding only happens when the
  account row is missing. Use the console's reset-password action for accounts that already exist.

Rotate all secrets with `FORCE=1 bash scripts/init-secrets.sh` while the stack is stopped, then update the DB/admin credentials as documented in README.

For optional TLS, place `fullchain.pem` and `privkey.pem` under `secrets/tls/` and use the TLS Compose overlay:

```bash
docker compose -f docker-compose.yml -f docker-compose.tls.yml up -d --build
```

The overlay keeps only `8081` exposed and serves HTTPS on it. Replace `server_name _` in `web-admin/nginx-tls.conf` with your domain after DNS and certificate issuance.
