# Eduinnovate Deployment Kit

Automated, production-ready Docker Compose deployment kit for **Eduinnovate** (Frappe/ERPNext-based) with Traefik reverse proxy, Let's Encrypt HTTPS, MariaDB, Redis, live progress bars, automatic database backups, and automated MariaDB password recovery.

---

## Table of Contents

1. [Architecture & Services](#1-architecture--services)
2. [Prerequisites](#2-prerequisites)
3. [Quick Start](#3-quick-start)
4. [Complete `install.sh` Command & Mode Reference](#4-complete-installsh-command--mode-reference)
5. [Configuration via `deploy.properties`](#5-configuration-via-deployproperties)
6. [Localhost Testing Guide (DNS & Browser HSTS Bypass)](#6-localhost-testing-guide-dns--browser-hsts-bypass)
7. [Production Server Deployment Guide](#7-production-server-deployment-guide)
8. [Backups, Upgrades, Downgrades & Recovery](#8-backups-upgrades-downgrades--recovery)
9. [Troubleshooting](#9-troubleshooting)
10. [Uninstalling](#10-uninstalling)

---

## 1. Architecture & Services

Running `install.sh` deploys and orchestrates the following containers under a single Docker Compose project (default project name: `eduinnovate`):

| Service | Role |
| :--- | :--- |
| **`traefik`** | Edge reverse proxy (ports `80` & `443`), automatic HTTP $\rightarrow$ HTTPS redirect, and Let's Encrypt TLS certificate management |
| **`frontend`** | Nginx static asset server and reverse proxy to backend/websocket |
| **`backend`** | Frappe/Gunicorn Python application server |
| **`websocket`** | Node.js Socket.IO server for real-time Desk updates |
| **`queue-short`** | RQ worker for fast background jobs |
| **`queue-long`** | RQ worker for heavy background jobs (imports, reports, backups) |
| **`scheduler`** | Frappe scheduled task runner |
| **`db`** | MariaDB 10.6 database (`utf8mb4`) |
| **`redis-cache`** | Redis in-memory cache |
| **`redis-queue`** | Redis job queue & Socket.IO pub/sub broker |

---

## 2. Prerequisites

- **OS:** Ubuntu 20.04 / 22.04 / 24.04 (or any Linux host with `systemd`)
- **Required packages:** `docker`, Docker Compose plugin (`docker compose`), `openssl`, `flock`, `curl`
- **Free host ports:** `80` and `443` must not be occupied by Nginx, Apache, or another reverse proxy
- **GHCR Access:** If `ghcr.io/sanjkoshi/eduinnovate` is private, you need a GitHub Personal Access Token (PAT) with `read:packages` scope

---

## 3. Quick Start

```bash
cd eduinnovate-deployment-kit
chmod +x install.sh uninstall.sh
sudo bash install.sh
```

By default, `install.sh` runs in **manual review mode**:
1. Generates `deploy.properties` pre-filled with smart defaults (or values from your existing `.env`).
2. Displays the active configuration table.
3. Lets you press **`[Enter]`** to deploy immediately, or press **`e`** to edit `deploy.properties` first.
4. Automatically deletes `deploy.properties` once deployment completes (unless `--keep-properties` is passed) and writes login details to `CREDENTIALS.txt`.

---

## 4. Complete `install.sh` Command & Mode Reference

### Execution Modes (`--mode <mode>`)

| Command | Mode Description |
| :--- | :--- |
| `sudo bash install.sh`<br>*(or `--mode manual`)* | **Default Interactive Review:** Generates `deploy.properties`, displays the summary table, and waits for `[Enter]` to deploy or `e` to edit properties before starting. |
| `sudo bash install.sh --mode default` | **Unattended / Auto Deploy:** Runs completely non-interactively using defaults, existing `.env`, or any CLI overrides provided. |
| `sudo bash install.sh --mode redeploy` | **Unattended Redeploy / Upgrade:** Pulls the target image tag, takes a backup of the existing site, runs `bench migrate`, clears cache, and restarts all containers. |
| `sudo bash install.sh --mode new` | **Unattended Fresh Install (Mode 1):** Deploys a brand-new individual instance without prompts. Fails safely if a database volume already exists for the project. |
| `sudo bash install.sh --mode separate` | **Unattended Separate Instance (Mode 2):** Deploys an isolated stack for another team/environment under a distinct `--project` name and `--domain`. |
| `sudo bash install.sh --mode edit` | **Editor-First Mode:** Immediately opens `deploy.properties` in `nano`/`vi`, then deploys automatically when you save and exit the editor. |
| `sudo bash install.sh --prompts` | **Classic Step-by-Step Prompts:** Prompts for every field one by one in the terminal instead of using `deploy.properties`. |

---

### All CLI Flags & Options

#### Deployment Target & Credentials
| Flag | Default | Description |
| :--- | :--- | :--- |
| `--tag <tag>` | `0.0.2` | Docker image tag from `ghcr.io/sanjkoshi/eduinnovate` to deploy (e.g., `0.0.2`, `0.0.3`). |
| `--project <name>` | `eduinnovate` | Docker Compose project name (lowercase letters, digits, `-`, `_`). Isolates volumes & networks. |
| `--domain <domain>` | `test.inovschool.com` | Public domain name routed by Traefik and used for Let's Encrypt TLS. |
| `--site <site>` | Same as `--domain` | Frappe site folder name inside `sites/`. |
| `--email <email>` | `sanj.koshi@gmail.com` | Email address registered with Let's Encrypt for TLS expiry alerts. |
| `--mysql-password <pass>` | `123` | MariaDB `root` password. |
| `--admin-password <pass>` | `admin` | Frappe `Administrator` web login password (minimum 4 characters, no spaces). |
| `--env-file <path>` | `./.env` | Load initial settings from a previous `.env` file. |
| `--properties <path>` | `./deploy.properties` | Use a custom key-value properties file path. |

#### Automation, Safety & Recovery Flags
| Flag | Description |
| :--- | :--- |
| `--redeploy` | Force pull and redeploy even if the exact same image tag is already running. |
| `--recreate-broken` | Automatically recreate the site database (`bench new-site --force`) if a half-installed/broken site directory is detected. |
| `--no-auto-reset-db` | Disable automatic MariaDB `root` password reset if an existing database volume rejects the configured password. |
| `--keep-properties` | Keep `deploy.properties` on disk after deployment finishes (by default it is deleted for security). |
| `-y`, `--yes` | Auto-confirm confirmation prompts. |
| `-h`, `--help` | Print built-in CLI help and exit. |

---

### Common Real-World Scenarios (Copy-Paste Examples)

1. **First-time deployment on a server (review defaults first):**
   ```bash
   sudo bash install.sh --mode manual
   ```

2. **Zero-touch fresh deployment with custom domain and passwords:**
   ```bash
   sudo bash install.sh --mode new \
     --project eduinnovate \
     --domain school.example.com \
     --email admin@example.com \
     --tag 0.0.2 \
     --mysql-password 123 \
     --admin-password admin
   ```

3. **One-command upgrade / redeploy to a new release tag (`0.0.3`):**
   ```bash
   sudo bash install.sh --mode redeploy --tag 0.0.3
   ```

4. **Re-run / repair the current deployment unattended:**
   ```bash
   sudo bash install.sh --mode default --redeploy
   ```

5. **Recover a broken/interrupted initial site installation:**
   ```bash
   sudo bash install.sh --mode default --recreate-broken
   ```

6. **Deploy a second independent instance on the same machine:**
   ```bash
   sudo bash install.sh --mode separate \
     --project eduinnovate-staging \
     --domain staging.inovschool.com \
     --tag 0.0.2
   ```

---

## 5. Configuration via `deploy.properties`

When running in `--mode manual` or `--mode edit`, the installer generates `deploy.properties` in the kit root:

```ini
# Deployment choice: 1 = New individual, 2 = New separate, 3 = Update / redeploy
MODE=1

# Compose project name & Docker image tag
PROJECT=eduinnovate
TAG=0.0.2
TRAEFIK_IMAGE=traefik:v3.6

# Public domain, Frappe site name & Let's Encrypt email
DOMAIN=test.inovschool.com
SITE_NAME=test.inovschool.com
ACME_EMAIL=sanj.koshi@gmail.com

# Credentials (defaults: MariaDB root = 123, Frappe Admin = admin, min 4 chars)
MYSQL_ROOT_PASSWORD=123
ADMIN_PASSWORD=admin
CHANGE_ADMIN_PASSWORD=false

# Automation & recovery flags (true / false)
AUTO_RESET_MYSQL_PASSWORD=true
REDEPLOY_SAME_TAG=true
RECREATE_BROKEN_SITE=false

# Optional: path to previous .env or backup folder name for downgrade restore
PREVIOUS_ENV_PATH=
RESTORE_BACKUP_NAME=
```

> **Note:** CLI flags always take highest precedence over values inside `deploy.properties`.

---

## 6. Localhost Testing Guide (DNS & Browser HSTS Bypass)

When testing this kit on your **local laptop/workstation** instead of a public server:
- Let's Encrypt cannot reach your local machine over the internet, so `install.sh` will complete all 7 stages and show a non-fatal warning: `[WARNING] HTTPS not confirmed yet...` while Traefik serves a local self-signed certificate.

### Step 1: Map the Domain to Localhost (`/etc/hosts`)
Run this command on your local machine to point `test.inovschool.com` (or your custom test domain) to `127.0.0.1`:

```bash
grep -q "test.inovschool.com" /etc/hosts || echo "127.0.0.1 test.inovschool.com" | sudo tee -a /etc/hosts
```

*(If you are using a custom local domain such as `test.local`, map it the same way:)*
```bash
grep -q "test.local" /etc/hosts || echo "127.0.0.1 test.local" | sudo tee -a /etc/hosts
```

### Step 2: Open in Browser & Bypass Self-Signed / HSTS Warning
1. Navigate to **`https://test.inovschool.com`** (or `https://test.local`).
2. **Standard SSL Warning:** Click **Advanced $\rightarrow$ Proceed to test.inovschool.com (unsafe)**.
3. **If Brave/Chrome blocks the page due to HSTS (`You cannot visit ... because the website uses HSTS`):**
   - Click once anywhere on the blank warning page background (not the address bar).
   - Type **`thisisunsafe`** directly on your keyboard — the page will load immediately.
   - *(Alternatively, open `brave://net-internals/#hsts` or `chrome://net-internals/#hsts`, enter `test.inovschool.com` under **Delete domain security policies**, and click **Delete**.)*
4. Log in with:
   - **Username:** `Administrator`
   - **Password:** `admin` *(or the value in `CREDENTIALS.txt`)*

### Step 3: Revert `/etc/hosts` When Switching Back to Live Server
When you finish local testing and want your laptop browser to reach the live production server again:

```bash
sudo sed -i '/test\.inovschool\.com/d' /etc/hosts
```

---

## 7. Production Server Deployment Guide

On your live production server (e.g., `root@erpnext`):

1. **Verify DNS:** Ensure an `A` record for `test.inovschool.com` points to your server's public IPv4 address.
2. **Verify Firewall:** Ensure inbound TCP ports `80` and `443` are open (`ufw allow 80/tcp && ufw allow 443/tcp`).
3. **Log in to GHCR (if the image is private):**
   ```bash
   sudo docker login ghcr.io
   ```
4. **Deploy:**
   ```bash
   cd eduinnovate-deployment-kit
   sudo bash install.sh --mode default
   ```
   Traefik will automatically obtain a valid Let's Encrypt TLS certificate and print `[SUCCESS] HTTPS is working.` at the end.

---

## 8. Backups, Upgrades, Downgrades & Recovery

### Automatic Backups on Redeploy
Whenever `MODE=3` (`--mode redeploy`) runs on an existing deployment, `install.sh` automatically runs `bench --site <SITE_NAME> backup --with-files` using the **old** container image before migrating the database, saving archives under:
```text
eduinnovate-deployment-kit/backups/<YYYYMMDD-HHMMSS>_<old-tag>/
```

### Rolling Back / Downgrading
Because Frappe database migrations are forward-only, downgrading to an older image tag requires restoring the matching pre-upgrade backup:
1. List available backup folders:
   ```bash
   ls -1 backups/
   ```
2. Run in manual/edit mode and set `TAG=<older-tag>` and `RESTORE_BACKUP_NAME=<backup-folder-name>` in `deploy.properties`:
   ```bash
   sudo bash install.sh --mode edit
   ```

### Automatic MariaDB Root Password Recovery
If an existing `db-data` volume has a different MariaDB `root` password from earlier runs, `install.sh` automatically spins up a temporary isolated `--skip-grant-tables --skip-networking` MariaDB recovery container, updates `'root'@'localhost'` and `'root'@'%'` to match `MYSQL_ROOT_PASSWORD`, removes the temporary container, and continues deployment without data loss.

---

## 9. Troubleshooting

### `docker pull` Stalls on Slow/Unstable Broadband or ISP CDN Routing
If `docker pull ghcr.io/sanjkoshi/eduinnovate:0.0.2` hangs on a local workstation after authenticating, stream the already-pulled image directly from your production server over SSH (uses zero extra disk space on the server):

```bash
sudo -v
ssh -C -o ServerAliveInterval=15 root@<SERVER_IP> "docker save ghcr.io/sanjkoshi/eduinnovate:0.0.2" | sudo docker load
sudo bash install.sh --mode default
```

### Useful Inspection Commands
```bash
# Check container health & status
docker compose -p eduinnovate ps

# View Traefik reverse proxy & Let's Encrypt SSL logs
docker compose -p eduinnovate logs -f traefik

# View Frappe backend logs
docker compose -p eduinnovate logs -f backend

# View full installer execution log
cat install.log
```

---

## 10. Uninstalling

To stop containers (and optionally remove volumes/data):

```bash
cd eduinnovate-deployment-kit
sudo bash uninstall.sh
```