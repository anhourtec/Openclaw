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
