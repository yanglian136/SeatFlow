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

Rotate with `FORCE=1 bash scripts/init-secrets.sh` while the stack is stopped, then update the DB/admin credentials as documented in README.

For optional TLS, place `fullchain.pem` and `privkey.pem` under `secrets/tls/` and use the TLS Compose overlay:

```bash
docker compose -f docker-compose.yml -f docker-compose.tls.yml up -d --build
```

The overlay keeps only `8081` exposed and serves HTTPS on it. Replace `server_name _` in `web-admin/nginx-tls.conf` with your domain after DNS and certificate issuance.
