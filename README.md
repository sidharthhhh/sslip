# Health Check API — EC2, Nginx, PM2 & Secure CI/CD

A zero-dependency Node.js health check API deployed on **AWS EC2 (Ubuntu)** with **Nginx** reverse proxy, **`sslip.io` domain + HTTPS (Certbot)**, **PM2** process management (auto-restart on reboot), **UFW** host firewall, and a **secure GitHub Actions CI/CD pipeline** that never leaves SSH open to `0.0.0.0/0`.

---

## Architecture Overview

```mermaid
flowchart LR
    Client["Client (Browser / curl)"] -->|"HTTPS :443 / HTTP :80"| SG["AWS Security Group<br/>(80, 443 open; 22 restricted)"]
    SG --> UFW["UFW Firewall<br/>(OpenSSH, 80, 443 only)"]
    UFW --> Nginx["Nginx Reverse Proxy<br/>EC2-PUBLIC-IP.sslip.io"]
    Nginx -->|"127.0.0.1:8080"| Node["Node.js API (server.js)<br/>Managed by PM2 + systemd"]

    Dev["git push main"] --> GHA["GitHub Actions<br/>security-check → deploy"]
    GHA -->|"Temp /32 SSH via IAM"| SG
    GHA -->|"rsync + make deploy"| Node
```

---

## Design Goals & Approach

1. **Minimal Attack Surface & Zero Dependencies:** Built with Node.js's built-in `node:http` module—no `npm install` bloat or third-party supply-chain risk.
2. **Internal-Only App Port:** Node.js binds strictly to `127.0.0.1:8080`. Only Nginx (`80`/`443`) faces the internet.
3. **One-Command Reproducible Setup:** A `Makefile` automates everything on a fresh Ubuntu EC2 instance (Node.js 22 LTS, PM2 + `systemd` reboot service, UFW, Nginx, `sslip.io`, Certbot HTTPS).
4. **No `0.0.0.0/0` SSH Access:** The EC2 Security Group only permanently allows SSH (`22`) from a trusted IP. During CI/CD, GitHub Actions temporarily authorizes only the runner's `/32` IP, deploys, and **always** revokes it afterward using a least-privilege IAM policy.
5. **Automated Checks & Verification:** Every push to `main` runs syntax, secret-tracking, and dependency checks before deploying, then verifies both local and public `/health` responses.

---

## API Specification

| Method | Path | Response |
| --- | --- | --- |
| `GET` / `HEAD` | `/health` | `200 OK` JSON health payload |
| Any other | `*` | `404 Not Found` JSON error |

**Example response (`GET /health`):**
```json
{
  "status": "ok",
  "uptime": 12,
  "timestamp": "2026-12-26T06:32:15.123Z"
}
```

**Live Endpoint:**
- **HTTPS:** [https://3.107.41.38.sslip.io/health](https://3.107.41.38.sslip.io/health)

> **Availability Notice:** This deployment is hosted for evaluation purposes and will be **terminated after Tuesday (December 29, 2026)** to manage AWS EC2 infrastructure costs. After decommissioning, the endpoint above will no longer be reachable; the repository remains fully reproducible via `make setup` or the GitHub Actions pipeline.

**Security headers included on all responses:**
- `X-Content-Type-Options: nosniff`
- `X-Frame-Options: DENY`
- `Cache-Control: no-store` (on `/health`)

---

## Project Structure

```text
.
├── server.js                      # Zero-dependency Node.js health check API (127.0.0.1:8080)
├── package.json                   # Minimal manifest (no external dependencies)
├── ecosystem.config.cjs           # PM2 configuration (autorestart, memory limit)
├── Makefile                       # Automated EC2 setup, UFW, PM2, Nginx, SSL, and deploy
├── nginx/
│   └── health-api.conf.template   # Nginx reverse proxy template for sslip.io
├── .github/
│   └── workflows/
│       └── deploy.yml             # CI/CD: security checks + temp SG SSH + rsync + verify
├── SECURITY.md                    # Concise security summary and IAM policy reference
└── .gitignore                     # Ignores *.pem, .env, node_modules/, *.log
```

---

## Implementation Breakdown

### 1. AWS EC2 & Network Security
- Launched an Ubuntu EC2 instance in the default VPC.
- **Security Group inbound rules:**
  - `SSH (22)` → Restricted to trusted IP (`/32`) only — **no `0.0.0.0/0`**.
  - `HTTP (80)` → `0.0.0.0/0` (Nginx & Let's Encrypt ACME challenge).
  - `HTTPS (443)` → `0.0.0.0/0` (TLS traffic).
  - Port `8080` is **not exposed**.
- **Minimal IAM Policy** attached to a dedicated `github-actions-deploy` IAM user (no console access, no admin permissions):
  ```json
  {
    "Version": "2012-10-17",
    "Statement": [
      {
        "Effect": "Allow",
        "Action": [
          "ec2:AuthorizeSecurityGroupIngress",
          "ec2:RevokeSecurityGroupIngress"
        ],
        "Resource": "arn:aws:ec2:<REGION>:<ACCOUNT_ID>:security-group/<SG_ID>"
      }
    ]
  }
  ```

### 2. Node.js, PM2, Nginx & Reboot Persistence (`Makefile`)
- **`make install`** — Installs `ca-certificates`, `curl`, `gnupg`, `rsync`, `nginx`, `certbot`, `python3-certbot-nginx`, `ufw`, Node.js 22 LTS, and PM2 globally.
- **`make ufw`** — Configures UFW with default deny incoming, default allow outgoing, and allows only `OpenSSH` (`22`), `80/tcp`, and `443/tcp`.
- **`make pm2`** — Starts/reloads `health-api` via `ecosystem.config.cjs`, runs `pm2 save`, and registers `pm2 startup systemd` so the app restarts automatically after every EC2 reboot.
- **`make nginx`** — Auto-detects the EC2 public IP (IMDSv2 first, with fallback to `checkip.amazonaws.com` / `ifconfig.me`), renders `nginx/health-api.conf.template` for `<EC2-PUBLIC-IP>.sslip.io`, disables the default site, validates with `nginx -t`, and reloads Nginx.
- **`make ssl`** — Runs `certbot --nginx --non-interactive --agree-tos --redirect` to configure HTTPS with automatic HTTP→HTTPS redirection (falls back gracefully to HTTP with a warning if ports 80/443 are blocked or rate-limited).
- **`make setup`** — Runs `install`, `ufw`, `pm2`, `nginx`, `ssl`, and `status` end-to-end.
- **`make deploy`** — Zero-touch deployment target called by GitHub Actions. On a fresh server (if `node`, `pm2`, or `nginx` is missing) it automatically runs `make setup`; on subsequent deploys it performs a PM2 reload, ensures Nginx/UFW are active, and prints status.

### 3. GitHub Actions CI/CD (`.github/workflows/deploy.yml`)
Triggered on every push to `main` (and manually via `workflow_dispatch`), with least-privilege `permissions: contents: read`.

1. **`security-check` job:**
   - Syntax validation (`node --check server.js`).
   - Fails the build if any `.pem`, `.key`, or `.env` file is tracked in Git.
   - Runs `npm audit --omit=dev` whenever a `package-lock.json` is present.
2. **`deploy` job** (runs only if `security-check` passes):
   - Dynamically fetches the runner's public IP and temporarily authorizes `<runner_ip>/32` on port `22` in the EC2 Security Group.
   - Syncs code to `/home/ubuntu/app` over SSH using `rsync -avz --delete` (excluding `.git`, `.github`, `node_modules`).
   - Executes `make deploy` on EC2 (reloads PM2, saves state, ensures Nginx & UFW are configured).
   - Verifies both local (`http://127.0.0.1:8080/health`) and public (`https://<domain>/health` with HTTP fallback) endpoints respond `200 OK`.
   - **Always** revokes the temporary `<runner_ip>/32` rule in an `if: always()` cleanup step—even if a deploy step fails.

---

## GitHub Secrets Configuration

Add these under **GitHub Repo → Settings → Secrets and variables → Actions**:

| Secret | Required | Description |
| --- | --- | --- |
| `EC2_HOST` | Yes | EC2 Public IPv4 address (or `<EC2-IP>.sslip.io`) |
| `EC2_USER` | Yes | `ubuntu` |
| `EC2_SSH_KEY` | Yes | Full contents of the EC2 `.pem` private key |
| `EC2_PORT` | No | SSH port (defaults to `22`) |
| `DEPLOY_PATH` | No | Remote deploy directory (defaults to `/home/ubuntu/app`) |
| `AWS_ACCESS_KEY_ID` | For restricted SSH | Access key for the minimal IAM user |
| `AWS_SECRET_ACCESS_KEY` | For restricted SSH | Secret key for the minimal IAM user |
| `AWS_REGION` | For restricted SSH | AWS region (e.g. `ap-southeast-2`) |
| `EC2_SG_ID` | For restricted SSH | Security group ID (e.g. `sg-0123456789abcdef0`) |

---

## Common Operations

### First-Time Manual Setup on EC2 (Optional)
GitHub Actions runs `make setup` automatically on the first deploy if needed. To run it manually:
```bash
sudo apt-get update -y && sudo apt-get install -y make && make setup
```
Optional overrides:
```bash
make setup IP=1.2.3.4 EMAIL=you@example.com
```

### Verify Status & Logs on EC2
```bash
make status   # PM2 status, Nginx status, and local /health output
make logs     # Tail last 50 lines of PM2 logs
```

### Rollback a Bad Code Change
```bash
git revert HEAD
git push
```
GitHub Actions automatically syncs the reverted code (`rsync --delete`), reloads PM2, and re-verifies `/health`.

*(Note: `git revert` rolls back repository code; AWS IAM/SG rules and already-installed system packages remain configured on AWS/EC2.)*

---

## Security Summary

See [SECURITY.md](./SECURITY.md) for the standalone security reference sheet covering:
- Loopback-only Node.js binding (`127.0.0.1:8080`)
- No `0.0.0.0/0` SSH exposure + ephemeral runner IP whitelisting
- Least-privilege IAM policy scoped to a single Security Group ARN
- UFW host firewall rules
- Repository secret protection (`.gitignore` + CI secret check)
- HTTP security headers & `server_tokens off` in Nginx
