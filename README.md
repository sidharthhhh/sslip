# Health Check API (Node.js + PM2 + Nginx + sslip.io)

Zero-dependency Node.js API serving only `GET /health` on port `8080`, deployed on Ubuntu EC2 with PM2 (auto-restart on reboot), Nginx reverse proxy (`<EC2-PUBLIC-IP>.sslip.io`), and HTTPS via Let's Encrypt Certbot.

## Endpoint

- `GET /health` → `200 OK`
  ```json
  { "status": "ok", "uptime": 12, "timestamp": "2026-12-26T00:00:00.000Z" }
  ```
- Any other path → `404 Not Found`

## EC2 Security Group Ports

Open these inbound rules:
- **22 (SSH)** — your IP / GitHub Actions
- **80 (HTTP)** — `0.0.0.0/0` (needed for Nginx & Certbot)
- **443 (HTTPS)** — `0.0.0.0/0`

Port `8080` does **not** need to be open publicly; Nginx proxies traffic to `127.0.0.1:8080`.

## First-Time EC2 Setup (One Command)

SSH into your Ubuntu EC2 instance, clone/copy the repo, and run:

```bash
cd ~/app
make setup
```

Optional overrides:
```bash
make setup IP=1.2.3.4 EMAIL=you@example.com
```

`make setup` will:
1. Install Node.js 22 LTS, PM2, Nginx, Certbot, and `rsync`.
2. Start `health-api` with PM2 and register the systemd startup service so it restarts automatically on every reboot.
3. Detect the EC2 public IP and configure Nginx for `<EC2-PUBLIC-IP>.sslip.io` → `127.0.0.1:8080`.
4. Attempt HTTPS setup via `certbot --nginx --redirect`.

## GitHub Actions Secrets

Add these under **GitHub Repo → Settings → Secrets and variables → Actions**:

| Secret | Value |
| --- | --- |
| `EC2_HOST` | EC2 public IP or `<EC2-PUBLIC-IP>.sslip.io` |
| `EC2_USER` | `ubuntu` |
| `EC2_SSH_KEY` | Full contents of your EC2 private key (`.pem`) |
| `EC2_PORT` | *(Optional)* SSH port, defaults to `22` |
| `DEPLOY_PATH` | *(Optional)* Remote path, defaults to `/home/ubuntu/app` |

Every push to `main` syncs the code via `rsync` and runs `make deploy`.
