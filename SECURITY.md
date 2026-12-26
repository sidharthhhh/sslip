# Security & Deployment Summary

## Architecture

- **Runtime:** Zero-dependency Node.js (`node:http`) bound only to `127.0.0.1:8080`.
- **Process Manager:** PM2 (`ecosystem.config.cjs`) with `autorestart: true` and `systemd` startup service for automatic restart on reboot.
- **Reverse Proxy & Domain:** Nginx proxying `<EC2-PUBLIC-IP>.sslip.io` → `127.0.0.1:8080`, `server_tokens off`, HTTPS via Let's Encrypt Certbot.
- **CI/CD:** GitHub Actions (`security-check` → `deploy`) with least-privilege `permissions: contents: read`.

## Security Measures Implemented

1. **No Public Port 8080:** Node.js binds to loopback (`127.0.0.1:8080`). Only Nginx (80/443) is exposed externally.
2. **Restricted SSH (No `0.0.0.0/0`):**
   - Your trusted IP stays permanently allowed on TCP `22` in the EC2 Security Group.
   - During CI/CD, GitHub Actions dynamically authorizes only the runner's `/32` IP on port `22`, runs `rsync` + `make deploy`, verifies `/health`, and **always** revokes that `/32` IP in an `if: always()` cleanup step.
3. **Restricted IAM Policy for GitHub Actions:**
   Attach only this minimal inline policy to the IAM user used for CI/CD (replace `<REGION>`, `<ACCOUNT_ID>`, `<SG_ID>`):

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

4. **UFW Host Firewall (Ubuntu):**
   - Default deny incoming, allow outgoing.
   - Allows `OpenSSH` (22), `80/tcp`, `443/tcp` only.
5. **Secrets & Repository Protection:**
   - `.gitignore` blocks `*.pem`, `.env`, `node_modules/`, `*.log`.
   - CI/CD `security-check` job blocks tracked `.pem`/`.key`/`.env` files, runs `node --check server.js`, and runs `npm audit --omit=dev` when a lockfile is present.
6. **HTTP Security Headers:**
   - `server.js` sets `X-Content-Type-Options: nosniff` and `X-Frame-Options: DENY`.
   - Nginx hides version info (`server_tokens off`).

## GitHub Secrets

| Secret | Required | Value |
| --- | --- | --- |
| `EC2_HOST` | Yes | EC2 public IPv4 or `<EC2-IP>.sslip.io` |
| `EC2_USER` | Yes | `ubuntu` |
| `EC2_SSH_KEY` | Yes | Full contents of `.pem` private key |
| `EC2_PORT` | No | `22` (default) |
| `DEPLOY_PATH` | No | `/home/ubuntu/app` (default) |
| `AWS_ACCESS_KEY_ID` | For restricted SSH | Access key for minimal IAM user above |
| `AWS_SECRET_ACCESS_KEY` | For restricted SSH | Secret key for minimal IAM user above |
| `AWS_REGION` | For restricted SSH | e.g. `ap-south-1` |
| `EC2_SG_ID` | For restricted SSH | e.g. `sg-0123456789abcdef0` |
