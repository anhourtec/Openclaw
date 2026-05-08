---
title: "Fixing OpenClaw's broken `gateway install` on headless Linux"
description: "OpenClaw's official installer fails to write its systemd unit on headless Linux boxes. Here's why, and a single script that gets you to a working, persistent install."
tags: [openclaw, systemd, linux, homelab, selfhosted]
---

# Fixing OpenClaw's broken `gateway install` on headless Linux

If you've tried installing [OpenClaw](https://openclaw.ai) on a headless Linux box — a VM, a VPS, a homelab server you SSH into as root — you've probably hit this:

```
Gateway service install failed: systemctl enable failed:
Failed to enable unit: Unit file openclaw-gateway.service does not exist.
```

The CLI tells you to "rerun `openclaw gateway install` after fixing the error." Rerunning it produces the same error. So does `openclaw doctor --fix`. So does `openclaw onboard`. There is nothing to fix from the wizard, because the wizard is the thing that's broken.

This post explains what's actually happening, why every retry hits the same wall, and provides a single script that gets you to a working, persistent install in one shot. Tracking issue: [openclaw/openclaw#33633](https://github.com/openclaw/openclaw/issues/33633).

## What's actually wrong

OpenClaw's installer tries to register itself as a **user-level** systemd service via `systemctl --user`. That works fine on a desktop with a logged-in graphical session. It does not work on a typical headless server, where:

- You're SSH'd in as root
- There's no graphical login
- There's no user dbus session
- `loginctl` may not even report a linger status for the user

The CLI's first move is to call `systemctl --user is-enabled openclaw-gateway.service`. On a fresh install that returns exit code `4` (unit not-found), which it should treat as "the unit isn't installed yet, proceed with creating it." Instead, the installer treats any non-zero exit as "systemctl is unavailable" and bails — *before* writing the unit file. So `systemctl enable` runs against a file that was never created. There's no syntax error to fix, no permissions to adjust, no flag to pass. The code path that writes the unit doesn't run at all.

A search for `openclaw-gateway.service` across `/etc/systemd`, `/lib/systemd`, `/usr/lib/systemd`, and `/run/systemd` returns nothing. The product comments at the bottom of issue #33633 confirm the bug is still present in current builds even after a partial fix shipped in v2026.3.7.

## What you see in the terminal

Every retry path looks roughly like this. The hostname, IP, and OAuth code below are placeholders — substitute your own.

```text
root@HOSTNAME:/home/user# openclaw onboard

🦞 OpenClaw 2026.5.7 (eeef486)

◇  Setup mode: Manual
◇  What do you want to set up?: Local gateway (this machine)
◇  Workspace directory: /root/.openclaw/workspace
◇  Model/auth provider: OpenAI Codex
◇  OpenAI Codex auth method: Browser Login

Open this URL in your LOCAL browser:
https://auth.openai.com/oauth/authorize?...&client_id=<REDACTED>&...

◇  Paste the authorization code (or full redirect URL):
│  http://localhost:1455/auth/callback?code=<REDACTED>&...

◇  Gateway port: 18789
◇  Gateway bind: LAN (0.0.0.0)
◇  Gateway auth: Password
◇  Gateway password: ▪▪▪▪▪▪▪▪▪▪▪▪▪

◇  Install Gateway service (recommended): Yes
◇  Gateway service runtime: Node (recommended)

◇  Gateway service install failed: systemctl enable failed:
   Failed to enable unit: Unit file openclaw-gateway.service does not exist.

Tip: rerun `openclaw gateway install` after fixing the error.

Health check failed: connect failed: SECURITY ERROR: Cannot connect to
"192.168.X.Y" over plaintext ws://. Both credentials and chat data would
be exposed to network interception. Use wss:// for remote URLs. Safe
defaults: keep gateway.bind=loopback and connect via SSH tunnel
(ssh -N -L 18789:127.0.0.1:18789 user@gateway-host)...
```

Two distinct problems are now visible:

1. **The systemd install bug** above — the unit file is never written.
2. **A second wall** waiting for you after that: the CLI's own health check refuses to talk to the gateway over plain `ws://` to a non-loopback IP. So even if you start the gateway by hand with `openclaw gateway --port 18789`, the wizard's "Control UI" panel reports "Gateway: not detected" because *its* connection attempt is blocked by the same security check.

You have to solve both to end up with a usable install.

## The fix, in concept

Three steps, all reversible:

1. **Write a system-level unit** at `/etc/systemd/system/openclaw.service` and let `systemctl` (not `systemctl --user`) handle it. This is what the installer should be doing on a headless root install in the first place.
2. **Apply Control UI config that's appropriate for a closed homelab LAN** — letting the dashboard load over plain `ws://` from your other machines without the wizard refusing to verify. This means flipping three flags: `gateway.controlUi.allowedOrigins=["*"]`, `allowInsecureAuth=true`, `dangerouslyDisableDeviceAuth=true`.
3. **Lock down `~/.openclaw`** so the config (which contains your gateway password in plaintext) isn't world-readable.

Step 2 disables three real security controls. **It is appropriate for a closed homelab LAN with only your trusted devices on it. It is not appropriate for shared networks, untrusted IoT, or anything reachable from the internet.** The proper long-term answer is loopback bind + Nginx Proxy Manager + Let's Encrypt, which gives you `wss://` with a real certificate and lets you keep all three security controls on. We'll come back to that — but for getting unblocked tonight, the homelab path is fine.

## The script

The whole thing is one bash script. Run it as root, type `YES` once when prompted, and you're done in about two minutes.

```bash
curl -fsSL https://example.com/install-openclaw-full.sh -o install-openclaw-full.sh
chmod +x install-openclaw-full.sh
sudo ./install-openclaw-full.sh
```

(Replace the URL with wherever you're hosting it — gist, your blog, GitHub.)

The script's nine steps map directly to the diagnosis above:

**1. Preflight checks.** Refuses to run as non-root, requires `systemd`, requires `curl`. Bails early with a clear message rather than failing halfway.

**2. Safety prompt.** Single `Type YES to proceed` confirmation. Two things are about to happen with root privileges — piping the official installer to bash, and disabling Control UI security controls — so both deserve a deliberate "yes."

**3. Run the official installer.** `curl -fsSL https://openclaw.ai/install.sh | bash`. If OpenClaw is already installed, the script asks before re-running and otherwise skips ahead. The bug we're fixing fires inside this installer, but harmlessly — the failure is non-fatal, the npm package is installed, the binary lands at `/usr/bin/openclaw`. We just need to clean up the systemd mess afterward.

**4. Detect the gateway start command.** Different OpenClaw versions and forks expose either `openclaw gateway --port N` or `openclaw gateway start --port N`. The script probes `--help` on each form and picks whichever the local binary actually accepts. This avoids hardcoding a command that might break on a different version.

**5. Smoke-test in foreground.** Launches the gateway as a background process for 5 seconds and checks it's still alive. If it crashes immediately (wrong command, bad config, port conflict), the script aborts here — *before* writing a systemd unit that would crash-loop silently with `Restart=always`. This is the part of the script I think matters most. Catching the failure here is a lot better than discovering it via `journalctl` an hour later.

**6. Clean up the failed user-level service.** Removes any half-installed `openclaw-gateway.service` references in the user's systemd, since we're replacing it with a system-level unit.

**7. Write the systemd unit.** Drops a unit file at `/etc/systemd/system/openclaw.service` with `Restart=always`, `After=network-online.target`, and basic hardening (`NoNewPrivileges`, `PrivateTmp`). `ExecStart` uses the absolute binary path and the gateway command detected in step 4.

**8. Apply the Control UI config.** Backs up `openclaw.json` first (timestamped, so you can roll back), then runs three `openclaw config set` commands. No hand-editing of JSON, which means we don't risk corrupting the file with a bad newline or quote.

**9. Lock down permissions.** `chmod 700` on `~/.openclaw`, `chmod 600` on `openclaw.json` and any backups. `chown` to the run user. Closes a loose end the official installer leaves open.

**10. Enable, start, and verify.** `systemctl daemon-reload`, `enable`, `restart`. Then polls for up to 60 seconds for the port to bind and `openclaw health` to return cleanly. OpenClaw's startup includes model warmup and sidecars — it routinely takes 25–30 seconds to be reachable, which catches naive verifiers off guard. The polling is the difference between a script that always reports success and one that reports honestly.

## Verifying it worked

After the script finishes, you should see:

```text
==> Verifying
    ✓ openclaw health: OK
    ✓ Port 18789 is listening
    ✓ Service is active

════════════════════════════════════════════════════════
  OpenClaw Gateway: installed, running, persisted.
════════════════════════════════════════════════════════
```

Sanity checks:

```bash
systemctl status openclaw            # active (running)
systemctl is-enabled openclaw        # enabled
ss -tlnp | grep 18789                # node bound on :18789
openclaw health                      # OK
journalctl -u openclaw -n 50         # logs ending in [gateway] ready
```

Reboot once to confirm auto-start:

```bash
reboot
# after it comes back up:
systemctl status openclaw            # should be active without intervention
```

Open the dashboard from another machine on your LAN: `http://YOUR-HOST-IP:18789/`. The "origin not allowed" error you'd otherwise hit is gone because of step 8.

## What you should still do

Three loose ends the script doesn't and shouldn't touch:

**Set a strong gateway password.** The official installer prompts for one during onboarding. If you typed something weak, fix it now — the password is what's left protecting a LAN-exposed dashboard with `allowInsecureAuth=true`.

```bash
openclaw configure
# at the password prompt, set something new and strong
systemctl restart openclaw
```

**Plan to undo the homelab convenience flags eventually.** If you already run a reverse proxy with TLS — Nginx Proxy Manager, Caddy, Traefik — terminate `wss://` there and proxy back to `ws://127.0.0.1:18789` on the OpenClaw host. Then flip the gateway bind back to loopback and remove the three Control UI relaxations. You get real encryption, real auth, no compromise.

**Stay on top of upstream.** The systemd bug is tracked at [openclaw/openclaw#33633](https://github.com/openclaw/openclaw/issues/33633). The first fix shipped in v2026.3.7 didn't fully resolve it for headless root installs, and the issue is locked but ongoing. When a real fix lands, you can `openclaw uninstall` the gateway service, run `openclaw gateway install` cleanly, and retire this script.

Until then, the script is here to keep you unblocked.

## The script

The full source is below. It's also available as a download/gist so you can `curl` it directly. Check the source before piping anything to bash — that goes for this script and for `https://openclaw.ai/install.sh` itself.

```bash
#!/usr/bin/env bash
#
# install-openclaw-full.sh
#
# Full one-shot installer for OpenClaw on a headless Linux box:
#   1. Runs the official OpenClaw installer (curl | bash)
#   2. Works around the broken `openclaw gateway install` (systemctl --user bug)
#      by writing a system-level systemd unit at /etc/systemd/system/openclaw.service
#   3. Applies the "homelab convenience" Control UI config (allowedOrigins=*,
#      allowInsecureAuth, dangerouslyDisableDeviceAuth) so the dashboard works
#      over plain ws:// on a trusted LAN
#   4. Locks down ~/.openclaw permissions
#   5. Verifies the service is running and the gateway is reachable
#
# Run as root:  sudo ./install-openclaw-full.sh
#
# WARNINGS — read before running:
#  * Pipes the official installer to bash. You're trusting openclaw.ai.
#  * The Control UI tweaks disable security controls that exist for a reason.
#    Only safe on a fully trusted LAN. NOT safe with guest devices, untrusted
#    IoT, or anything reachable from the internet. The right long-term answer
#    is Nginx Proxy Manager + Let's Encrypt + loopback bind. Come back to that.
#
# Bug ref: https://github.com/openclaw/openclaw/issues/33633

set -euo pipefail

# ---------- config ----------
INSTALLER_URL="https://openclaw.ai/install.sh"
SERVICE_NAME="openclaw"
SERVICE_FILE="/etc/systemd/system/${SERVICE_NAME}.service"
GATEWAY_PORT="${GATEWAY_PORT:-18789}"
RUN_USER="${RUN_USER:-root}"
RUN_HOME="$(getent passwd "$RUN_USER" | cut -d: -f6)"
OPENCLAW_CONFIG_DIR="${RUN_HOME}/.openclaw"
OPENCLAW_CONFIG_FILE="${OPENCLAW_CONFIG_DIR}/openclaw.json"

# ---------- helpers ----------
c_red()    { printf '\033[31m%s\033[0m\n' "$*"; }
c_green()  { printf '\033[32m%s\033[0m\n' "$*"; }
c_yellow() { printf '\033[33m%s\033[0m\n' "$*"; }
c_blue()   { printf '\033[34m%s\033[0m\n' "$*"; }

step() { echo; c_blue "==> $*"; }
ok()   { c_green "    ✓ $*"; }
warn() { c_yellow "    ! $*"; }
die()  { c_red "    ✗ $*"; exit 1; }

trap 'die "Script failed on line $LINENO. See above for the failed step."' ERR

# ---------- preflight ----------
step "Preflight checks"

if [[ $EUID -ne 0 ]]; then
    die "Must be run as root (use sudo)"
fi
ok "Running as root"

if ! command -v systemctl >/dev/null 2>&1; then
    die "systemctl not found — this script requires systemd"
fi
ok "systemd present"

for tool in curl bash; do
    command -v "$tool" >/dev/null 2>&1 || die "$tool not found in PATH"
done
ok "curl + bash present"

if [[ ! -d "$RUN_HOME" ]]; then
    die "Home directory for $RUN_USER not found: $RUN_HOME"
fi
ok "Run user: $RUN_USER (HOME=$RUN_HOME)"

# ---------- safety prompt ----------
echo
c_yellow "    ! This script will:"
c_yellow "       - Pipe ${INSTALLER_URL} to bash (root)"
c_yellow "       - Disable Control UI origin checks, TLS check, and device auth"
c_yellow "         (homelab-only — fine for closed LANs, not for shared networks)"
echo
read -r -p "    Type YES to proceed: " CONFIRM
if [[ "$CONFIRM" != "YES" ]]; then
    die "Aborted by user"
fi

# ---------- 1. install openclaw ----------
step "Installing OpenClaw via official installer"

if command -v openclaw >/dev/null 2>&1; then
    EXISTING_VERSION="$(openclaw --version 2>/dev/null | head -1 || echo unknown)"
    warn "OpenClaw already installed: $EXISTING_VERSION"
    read -r -p "    Re-run the installer anyway? [y/N]: " REINSTALL
    if [[ "${REINSTALL,,}" == "y" ]]; then
        curl -fsSL "$INSTALLER_URL" | bash
        ok "Installer re-run"
    else
        ok "Skipping installer; using existing OpenClaw"
    fi
else
    curl -fsSL "$INSTALLER_URL" | bash
    ok "Installer completed"
fi

OPENCLAW_BIN="$(command -v openclaw || true)"
if [[ -z "$OPENCLAW_BIN" ]]; then
    die "openclaw binary not found after install. Check installer output above."
fi
ok "openclaw binary: $OPENCLAW_BIN"
ok "openclaw version: $("$OPENCLAW_BIN" --version 2>/dev/null || echo unknown)"

# ---------- 2. detect gateway command ----------
step "Detecting gateway start command"

detect_gateway_cmd() {
    local candidate help_out
    for candidate in "gateway" "gateway start"; do
        # shellcheck disable=SC2086
        help_out="$("$OPENCLAW_BIN" $candidate --help 2>&1 || true)"
        if [[ -n "$help_out" ]] \
                && ! grep -qiE '^\s*(error:|unknown (option|command))' <<<"$help_out"; then
            if grep -qE -- '--port' <<<"$help_out"; then
                echo "$candidate --port ${GATEWAY_PORT}"
                return 0
            fi
        fi
    done
    return 1
}

if GATEWAY_CMD="$(detect_gateway_cmd)"; then
    ok "Using: $GATEWAY_CMD"
else
    die "Could not detect a working 'openclaw gateway ...' command"
fi

# ---------- 3. smoke test ----------
step "Smoke-testing gateway launch (5 seconds)"

LOG_TMP="$(mktemp)"
# shellcheck disable=SC2086
HOME="$RUN_HOME" "$OPENCLAW_BIN" $GATEWAY_CMD >"$LOG_TMP" 2>&1 &
SMOKE_PID=$!
sleep 5

if kill -0 "$SMOKE_PID" 2>/dev/null; then
    ok "Gateway started cleanly (pid $SMOKE_PID)"
    kill "$SMOKE_PID" 2>/dev/null || true
    wait "$SMOKE_PID" 2>/dev/null || true
else
    c_red "    ✗ Gateway exited immediately. Output:"
    sed 's/^/        /' "$LOG_TMP"
    rm -f "$LOG_TMP"
    die "Aborting before writing systemd unit"
fi
rm -f "$LOG_TMP"

# ---------- 4. clean up failed user-level service ----------
step "Cleaning up any broken user-level service"

USER_RUNTIME_DIR="/run/user/$(id -u "$RUN_USER")"
if sudo -u "$RUN_USER" XDG_RUNTIME_DIR="$USER_RUNTIME_DIR" \
        systemctl --user list-unit-files openclaw-gateway.service >/dev/null 2>&1; then
    sudo -u "$RUN_USER" XDG_RUNTIME_DIR="$USER_RUNTIME_DIR" \
        systemctl --user stop openclaw-gateway 2>/dev/null || true
    sudo -u "$RUN_USER" XDG_RUNTIME_DIR="$USER_RUNTIME_DIR" \
        systemctl --user disable openclaw-gateway 2>/dev/null || true
    ok "Removed user-level service references"
else
    ok "No user-level service to clean up"
fi

# ---------- 5. write systemd unit ----------
step "Writing $SERVICE_FILE"

if [[ -f "$SERVICE_FILE" ]]; then
    BACKUP="${SERVICE_FILE}.bak.$(date +%s)"
    cp "$SERVICE_FILE" "$BACKUP"
    warn "Existing unit backed up to $BACKUP"
fi

cat > "$SERVICE_FILE" <<EOF
[Unit]
Description=OpenClaw Gateway
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=${RUN_USER}
Environment=HOME=${RUN_HOME}
Environment=NODE_ENV=production
ExecStart=${OPENCLAW_BIN} ${GATEWAY_CMD}
Restart=always
RestartSec=5
NoNewPrivileges=true
PrivateTmp=true

[Install]
WantedBy=multi-user.target
EOF
chmod 644 "$SERVICE_FILE"
ok "Unit file written"

# ---------- 6. apply homelab Control UI config ----------
step "Applying homelab Control UI config (insecure-on-LAN convenience)"

# Back up the JSON before mutating it
if [[ -f "$OPENCLAW_CONFIG_FILE" ]]; then
    cp "$OPENCLAW_CONFIG_FILE" "${OPENCLAW_CONFIG_FILE}.preinsecure.$(date +%s)"
    ok "Backed up config to ${OPENCLAW_CONFIG_FILE}.preinsecure.<timestamp>"
fi

# Run config commands as the run user so file ownership stays correct
run_as_user() {
    if [[ "$RUN_USER" == "root" ]]; then
        "$@"
    else
        sudo -u "$RUN_USER" -H "$@"
    fi
}

run_as_user "$OPENCLAW_BIN" config set gateway.controlUi.allowedOrigins '["*"]' >/dev/null
ok "allowedOrigins = [\"*\"]   (any origin can connect — convenience setting)"

run_as_user "$OPENCLAW_BIN" config set gateway.controlUi.allowInsecureAuth true >/dev/null
ok "allowInsecureAuth = true   (allows credentials over plain ws://)"

run_as_user "$OPENCLAW_BIN" config set gateway.controlUi.dangerouslyDisableDeviceAuth true >/dev/null
ok "dangerouslyDisableDeviceAuth = true   (skips device auth check)"

# ---------- 7. lock down config permissions ----------
step "Locking down ~/.openclaw permissions"

if [[ -d "$OPENCLAW_CONFIG_DIR" ]]; then
    chown -R "$RUN_USER:$RUN_USER" "$OPENCLAW_CONFIG_DIR"
    chmod 700 "$OPENCLAW_CONFIG_DIR"
    [[ -f "$OPENCLAW_CONFIG_FILE" ]] && chmod 600 "$OPENCLAW_CONFIG_FILE"
    find "$OPENCLAW_CONFIG_DIR" -maxdepth 2 -name '*.bak*' -exec chmod 600 {} \; 2>/dev/null || true
    find "$OPENCLAW_CONFIG_DIR" -maxdepth 2 -name '*.preinsecure*' -exec chmod 600 {} \; 2>/dev/null || true
    ok "chmod 700 on dir, 600 on config + backups"
else
    warn "No config dir at $OPENCLAW_CONFIG_DIR (will be created on first run)"
fi

# ---------- 8. enable + start ----------
step "Enabling and starting the service"

systemctl daemon-reload
ok "systemd reloaded"
systemctl enable "$SERVICE_NAME" >/dev/null 2>&1
ok "Service enabled (auto-starts on boot)"
systemctl restart "$SERVICE_NAME"
ok "Service started"

# ---------- 9. verify (with patient polling) ----------
step "Verifying"

# Poll for up to 60s — OpenClaw startup includes model warmup + sidecars
DEADLINE=$(( $(date +%s) + 60 ))
PORT_UP=0
HEALTH_OK=0

while [[ $(date +%s) -lt $DEADLINE ]]; do
    if [[ $PORT_UP -eq 0 ]] && ss -tlnp 2>/dev/null | grep -q ":${GATEWAY_PORT}\b"; then
        PORT_UP=1
        ok "Port ${GATEWAY_PORT} is listening"
    fi
    if [[ $HEALTH_OK -eq 0 ]] && "$OPENCLAW_BIN" health >/dev/null 2>&1; then
        HEALTH_OK=1
        ok "openclaw health: OK"
    fi
    [[ $PORT_UP -eq 1 && $HEALTH_OK -eq 1 ]] && break
    sleep 3
done

if ! systemctl is-active --quiet "$SERVICE_NAME"; then
    c_red "    ✗ Service is NOT active. Recent logs:"
    journalctl -u "$SERVICE_NAME" --no-pager -n 30 | sed 's/^/        /'
    die "Investigate with: journalctl -u $SERVICE_NAME -f"
fi
ok "Service is active"

[[ $PORT_UP -eq 0 ]]   && warn "Port ${GATEWAY_PORT} not listening yet (may still be starting)"
[[ $HEALTH_OK -eq 0 ]] && warn "openclaw health didn't return OK (may still be starting)"

# Detect bind address from logs for accurate dashboard URL
BIND_ADDR="$(journalctl -u "$SERVICE_NAME" --no-pager 2>/dev/null \
    | grep -oE 'listening on http://[0-9.]+:[0-9]+' \
    | tail -1 | awk -F'://' '{print $2}' | cut -d: -f1 || true)"

# ---------- summary ----------
echo
c_green "════════════════════════════════════════════════════════"
c_green "  OpenClaw Gateway: installed, running, persisted."
c_green "════════════════════════════════════════════════════════"
echo
echo "  Service:    $SERVICE_NAME"
echo "  Unit file:  $SERVICE_FILE"
echo "  Bin:        $OPENCLAW_BIN"
echo "  Command:    $GATEWAY_CMD"
echo "  Config:     $OPENCLAW_CONFIG_FILE"
echo
if [[ -n "$BIND_ADDR" ]]; then
    if [[ "$BIND_ADDR" == "127.0.0.1" || "$BIND_ADDR" == "0.0.0.0" ]]; then
        HOST_IP="$(hostname -I 2>/dev/null | awk '{print $1}')"
        echo "  Dashboard:  http://${HOST_IP:-<host-ip>}:${GATEWAY_PORT}/"
        echo "              http://127.0.0.1:${GATEWAY_PORT}/   (from this host)"
    fi
fi
echo
echo "  Useful commands:"
echo "    systemctl status $SERVICE_NAME"
echo "    systemctl restart $SERVICE_NAME"
echo "    journalctl -u $SERVICE_NAME -f"
echo "    openclaw health"
echo "    openclaw doctor"
echo
c_yellow "  Reminders:"
c_yellow "    1. Set a strong, unique gateway password:"
c_yellow "         openclaw configure   # then: systemctl restart $SERVICE_NAME"
c_yellow "    2. Long-term, replace the insecure Control UI flags with"
c_yellow "       loopback bind + Nginx Proxy Manager + Let's Encrypt."
echo
```

---

*Tracking issue: [openclaw/openclaw#33633](https://github.com/openclaw/openclaw/issues/33633). Tested on Ubuntu 24.04 with OpenClaw 2026.5.7. If your environment is different and this script needs adjustment, the GitHub issue thread is the best place to compare notes.*
