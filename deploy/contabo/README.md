# Contabo production runbook

This directory runs the complete `otabek.dev` application on one VPS:

- Caddy is the only public container and binds ports 80/443.
- Nginx serves the compiled React SPA on the private `edge` network.
- Spring Boot serves `/api/*`, feed, sitemap, and preview documents.
- PostgreSQL is reachable only from Spring Boot on the internal `data` network.
- R2 and Resend remain external services.

Vercel, Render, and Neon remain rollback targets until the new stack has been
stable for seven days and a backup restoration has succeeded.

## 1. Provision and secure the host

Use Ubuntu 24.04 LTS with an SSH key. Before deploying the application:

1. Use the non-root `ubuntu` administrator and add it to the `docker` group.
   Membership in this group is effectively root-level access, so do not add
   application service accounts or untrusted users.
2. Disable SSH password authentication and direct root login only after the new
   key-based session has been tested in a second terminal.
3. Allow only SSH, HTTP, and HTTPS through the host and Contabo firewalls.
4. Install Docker Engine and the Compose plugin from Docker's official Ubuntu
   repository.
5. Enable unattended security upgrades and Contabo account 2FA.

Do not expose ports 5432 or 8080. Do not paste credentials into chat or shell
history.

## 2. Install the deployment files

Copy this directory to `/opt/personal-blog`, owned by `ubuntu` and restricted
to the Docker operators group:

```bash
sudo install -d -o ubuntu -g docker -m 0750 /opt/personal-blog
sudo cp -a deploy/contabo/. /opt/personal-blog/
sudo chown -R ubuntu:docker /opt/personal-blog
cp /opt/personal-blog/.env.example /opt/personal-blog/.env
chmod 0600 /opt/personal-blog/.env
```

Fill `.env` locally on the VPS. Use immutable `sha-...` image tags. Give the VPS
a fine-grained GitHub token with read-only package access, then authenticate:

```bash
docker login ghcr.io
```

The token is entered at the prompt and is not stored in `.env`.

## 3. Validate before starting

From `/opt/personal-blog`:

```bash
docker compose --env-file .env -f compose.production.yml config --quiet
docker compose --env-file .env -f compose.production.yml pull
```

For rehearsal, set `PRIMARY_DOMAIN`, `WWW_DOMAIN`, `API_DOMAIN`, and
`HEALTHCHECK_URL` to staging hostnames. Create DNS records for those hostnames
only; do not change the production records.

## 4. Restore a rehearsal database

Create a custom-format Neon backup with the PostgreSQL 17 client:

```bash
pg_dump --format=custom --no-owner --no-acl "$NEON_DATABASE_URL" > neon-rehearsal.dump
```

Start PostgreSQL, copy the dump to the VPS, and run the guarded restore:

```bash
docker compose --env-file .env -f compose.production.yml up -d postgres
CONFIRM_RESTORE=personal_blog ./scripts/restore-postgres.sh /absolute/path/neon-rehearsal.dump
```

The restore script refuses to run without the exact confirmation value. It
stops Spring Boot before replacing the database and verifies that the input is
a readable PostgreSQL custom dump.

## 5. Deploy and verify staging

```bash
./scripts/deploy.sh
```

The script records the currently running application images, pulls the new
immutable tags, waits for health checks, and restores the previous image pair
if the external smoke check fails.

Verify at minimum:

- home, projects, about, contact, and deep SPA links;
- published blog posts, search, tags, RSS, and sitemap;
- Telegram/Slack preview HTML for a blog URL;
- login, logout, CSRF, admin CRUD, comments, and newsletter flows;
- R2 upload/public fetch and Resend delivery;
- no public response on VPS ports 5432 or 8080;
- `flyway_schema_history` contains the expected successful V1-V14 rows.

## 6. Enable encrypted off-site backups

Use a separate, least-privilege R2 key and prefix for backups. Initialize the
restic repository once after `.env` is configured:

```bash
set -a; source .env; set +a
restic init
./scripts/backup-postgres.sh
restic snapshots
```

Install and enable the systemd timer:

```bash
sudo cp systemd/personal-blog-backup.* /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now personal-blog-backup.timer
systemctl list-timers personal-blog-backup.timer
```

The backup script validates every dump before upload and retains 7 daily, 4
weekly, and 6 monthly restic snapshots. A backup is not considered proven until
one snapshot has been restored into a disposable PostgreSQL database.

## 7. Production cutover

1. Reduce the Cloudflare DNS TTL in advance.
2. Put the old application into maintenance/read-only mode so Neon stops
   receiving writes.
3. Take a final Neon custom-format dump and restore it on Contabo.
4. Compare row counts and Flyway history, then run application smoke tests.
5. Point `otabek.dev`, `www.otabek.dev`, and `api.otabek.dev` to the VPS.
6. Use Cloudflare **Full (strict)** TLS and verify the origin certificate path.
7. Keep the old providers intact but prevent them from accepting writes.

Do not merely switch DNS back after Contabo has accepted production writes. A
rollback after that point must first copy those new records back to Neon.

## 8. Observation and retirement

For seven days, monitor HTTPS, application health, container restarts, memory,
disk, PostgreSQL, certificate renewal, and backup success. After the observation
period and a successful restore drill:

1. preserve final Contabo and Neon dumps;
2. remove the Vercel project, Render service, and Neon project;
3. revoke obsolete provider credentials and package tokens;
4. remove rollback-only DNS and configuration.

The old `vercel.app` address can only keep redirecting while the Vercel project
exists; Caddy cannot control a hostname owned by Vercel.
