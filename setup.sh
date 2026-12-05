#!/usr/bin/env bash
set -euo pipefail

# AI Agents VPS Provisioning Script (Ubuntu 26.04 LTS / 24.04 LTS / Debian)
# Sets up an isolated non-root user, firewall, Docker, Node.js, Python/uv,
# tmux auto-attach, and AI CLI agents (Claude Code, Codex CLI, Antigravity CLI).

TARGET_USER="${AI_USER:-dev}"
USER_PASSWORD="${AI_PASSWORD:-}"
RESET_PASSWORD=false
SSH_ONLY=false
SWAP_SIZE="${SWAP_SIZE:-4G}"
WITH_TAILSCALE=false
WITH_CODE_SERVER=false
INSTALL_DOCKER=true

usage() {
  cat <<'EOF'
Usage: sudo bash setup.sh [OPTIONS]

Provision a clean Ubuntu 26.04 LTS (also compatible with 24.04 LTS / Debian) VPS
for personal AI coding agents (Claude Code, OpenAI Codex CLI, Antigravity CLI (agy))
with tmux persistence.

Options:
  --user <name>         Target non-root username (default: dev, env: AI_USER)
  --password <pass>     Set explicit password (default: auto-generated for new user, env: AI_PASSWORD)
  --reset-password      Generate/set password even if user already exists
  --ssh-only            Disable SSH password login (requires existing SSH key)
  --swap <size>         Swapfile size, e.g. 2G, 4G, or 0 to disable (default: 4G, env: SWAP_SIZE)
  --with-tailscale      Install Tailscale for private mesh SSH access
  --with-code-server    Install code-server (VS Code in browser on 127.0.0.1:8080)
  --no-docker           Skip Docker installation
  -h, --help            Show this help message and exit
EOF
}

log() {
  printf '\n\033[1;34m[ai-agents]\033[0m %s\n' "$*"
}

warn() {
  printf '\033[1;33m[warn]\033[0m %s\n' "$*" >&2
}

die() {
  printf '\033[1;31m[error]\033[0m %s\n' "$*" >&2
  exit 1
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --user)
      [[ $# -ge 2 ]] || die "--user requires a value"
      TARGET_USER="$2"
      shift 2
      ;;
    --password)
      [[ $# -ge 2 ]] || die "--password requires a value"
      USER_PASSWORD="$2"
      shift 2
      ;;
    --reset-password)
      RESET_PASSWORD=true
      shift
      ;;
    --ssh-only)
      SSH_ONLY=true
      shift
      ;;
    --swap)
      [[ $# -ge 2 ]] || die "--swap requires a value"
      SWAP_SIZE="$2"
      shift 2
      ;;
    --with-tailscale)
      WITH_TAILSCALE=true
      shift
      ;;
    --with-code-server)
      WITH_CODE_SERVER=true
      shift
      ;;
    --no-docker)
      INSTALL_DOCKER=false
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      die "Unknown option: $1 (use --help for usage)"
      ;;
  esac
done

if [[ "${EUID}" -ne 0 ]]; then
  die "Please run as root (e.g. sudo bash setup.sh)"
fi

if ! command -v apt-get >/dev/null 2>&1; then
  die "This script requires Debian/Ubuntu (apt-get not found)."
fi

if [[ ! "$TARGET_USER" =~ ^[a-z_][a-z0-9_-]*$ ]]; then
  die "Invalid username: '$TARGET_USER'"
fi

export DEBIAN_FRONTEND=noninteractive

mkdir -p /etc/apt/apt.conf.d
cat > /etc/apt/apt.conf.d/99-dpkg-lock-timeout <<'EOF'
DPkg::Lock::Timeout "180";
EOF

apt_get() {
  apt-get -o DPkg::Lock::Timeout=180 "$@" </dev/null
}

run_remote_script() {
  local url="$1"
  local interp="${2:-sh}"
  local tmp rc=0
  tmp=$(mktemp)
  curl -fsSL "$url" -o "$tmp" </dev/null
  "$interp" "$tmp" </dev/null || rc=$?
  rm -f "$tmp"
  return "$rc"
}

generate_password() {
  python3 -c 'import secrets, string; alphabet = string.ascii_letters + string.digits; print("".join(secrets.choice(alphabet) for _ in range(20)))'
}

# ---------------------------------------------------------------------------
# 1. Base packages
# ---------------------------------------------------------------------------
log "Updating apt and installing base packages..."
apt_get update -y
apt_get install -y --no-install-recommends \
  ca-certificates \
  curl \
  git \
  tmux \
  ripgrep \
  jq \
  htop \
  build-essential \
  unzip \
  ufw \
  fail2ban \
  python3-systemd \
  gnupg \
  lsb-release \
  python3 \
  python3-pip \
  python3-venv

# ---------------------------------------------------------------------------
# 2. Swap file
# ---------------------------------------------------------------------------
if [[ "$SWAP_SIZE" != "0" ]]; then
  if [[ -f /swapfile ]] || swapon --show | grep -q .; then
    log "Swap already configured, skipping."
  else
    log "Creating ${SWAP_SIZE} swapfile..."
    if ! fallocate -l "$SWAP_SIZE" /swapfile 2>/dev/null; then
      # Fallback to dd if filesystem does not support fallocate
      SIZE_MB=$(numfmt --from=iec "$SWAP_SIZE" 2>/dev/null | awk '{print int($1/1048576)}' || echo 4096)
      dd if=/dev/zero of=/swapfile bs=1M count="$SIZE_MB" status=progress
    fi
    chmod 600 /swapfile
    mkswap /swapfile
    swapon /swapfile
    if ! grep -q '^/swapfile ' /etc/fstab; then
      echo '/swapfile none swap sw 0 0' >> /etc/fstab
    fi
  fi
fi

# ---------------------------------------------------------------------------
# 3. User creation & SSH key copy
# ---------------------------------------------------------------------------
TARGET_HOME="/home/${TARGET_USER}"
CREATED_NEW_USER=false
PASSWORD_DISPLAY=""

if id -u "$TARGET_USER" >/dev/null 2>&1; then
  log "User '${TARGET_USER}' already exists."
else
  log "Creating user '${TARGET_USER}'..."
  useradd -m -s /bin/bash "$TARGET_USER"
  CREATED_NEW_USER=true
fi

if [[ "$CREATED_NEW_USER" == true || "$RESET_PASSWORD" == true || -n "$USER_PASSWORD" ]]; then
  if [[ -z "$USER_PASSWORD" ]]; then
    USER_PASSWORD=$(generate_password)
  fi
  printf '%s:%s\n' "$TARGET_USER" "$USER_PASSWORD" | chpasswd
  PASSWORD_DISPLAY="$USER_PASSWORD"
  log "Password configured for '${TARGET_USER}'."
fi

usermod -aG sudo "$TARGET_USER"

SUDOERS_FILE="/etc/sudoers.d/${TARGET_USER}"
echo "${TARGET_USER} ALL=(ALL) NOPASSWD:ALL" > "${SUDOERS_FILE}.tmp"
chmod 440 "${SUDOERS_FILE}.tmp"
if visudo -cf "${SUDOERS_FILE}.tmp" >/dev/null 2>&1; then
  mv "${SUDOERS_FILE}.tmp" "$SUDOERS_FILE"
else
  rm -f "${SUDOERS_FILE}.tmp"
  die "Failed sudoers validation for ${TARGET_USER}"
fi

mkdir -p "${TARGET_HOME}/.ssh"
touch "${TARGET_HOME}/.ssh/authorized_keys"

if [[ -s /root/.ssh/authorized_keys ]]; then
  log "Copying authorized SSH keys from /root/.ssh/authorized_keys..."
  while IFS= read -r key; do
    [[ -z "$key" || "$key" == \#* ]] && continue
    if ! grep -qxF "$key" "${TARGET_HOME}/.ssh/authorized_keys"; then
      echo "$key" >> "${TARGET_HOME}/.ssh/authorized_keys"
    fi
  done < /root/.ssh/authorized_keys
fi

chmod 700 "${TARGET_HOME}/.ssh"
chmod 600 "${TARGET_HOME}/.ssh/authorized_keys"
chown -R "${TARGET_USER}:${TARGET_USER}" "${TARGET_HOME}/.ssh"

# ---------------------------------------------------------------------------
# 4. Firewall & fail2ban
# ---------------------------------------------------------------------------
log "Configuring UFW firewall and fail2ban..."
ufw default deny incoming
ufw default allow outgoing
ufw allow OpenSSH
ufw --force enable

mkdir -p /etc/fail2ban/jail.d
cat > /etc/fail2ban/jail.d/ai-agents-sshd.conf <<'EOF'
[DEFAULT]
banaction = ufw
banaction_allports = ufw

[sshd]
enabled = true
backend = systemd
journalmatch = _SYSTEMD_UNIT=ssh.service + _COMM=sshd
maxretry = 5
bantime = 10m
findtime = 10m
EOF

systemctl enable --now fail2ban
systemctl restart fail2ban

# ---------------------------------------------------------------------------
# 5. Node.js 24 LTS, GitHub CLI, Docker, uv
# ---------------------------------------------------------------------------
NEED_NODE=true
if command -v node >/dev/null 2>&1 && command -v npm >/dev/null 2>&1; then
  NODE_MAJOR=$(node -v | sed -E 's/^v([0-9]+).*/\1/')
  if [[ "$NODE_MAJOR" -ge 22 ]]; then
    NEED_NODE=false
    log "Node.js $(node -v) already installed."
  fi
fi

if [[ "$NEED_NODE" == true ]]; then
  log "Installing Node.js 24.x LTS..."
  run_remote_script "https://deb.nodesource.com/setup_24.x" bash
  apt_get install -y nodejs
fi

if ! command -v gh >/dev/null 2>&1; then
  log "Installing GitHub CLI (gh)..."
  mkdir -p -m 755 /etc/apt/keyrings
  curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg </dev/null | tee /etc/apt/keyrings/githubcli-archive-keyring.gpg >/dev/null
  chmod go+r /etc/apt/keyrings/githubcli-archive-keyring.gpg
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
    > /etc/apt/sources.list.d/github-cli.list
  apt_get update -y
  apt_get install -y gh
fi

if [[ "$INSTALL_DOCKER" == true ]]; then
  if command -v docker >/dev/null 2>&1; then
    log "Docker already installed."
  else
    log "Installing Docker..."
    run_remote_script "https://get.docker.com" sh
  fi
  systemctl enable --now docker
  usermod -aG docker "$TARGET_USER"
fi

run_as_user() {
  su - "$TARGET_USER" -c "$1" </dev/null
}

if [[ ! -x "${TARGET_HOME}/.local/bin/uv" ]]; then
  log "Installing uv (Python package manager) for ${TARGET_USER}..."
  run_as_user "curl -LsSf https://astral.sh/uv/install.sh | sh"
fi

# ---------------------------------------------------------------------------
# 6. AI CLI Agents (installed inside $HOME so updates/configs stay user-owned)
# ---------------------------------------------------------------------------
log "Preparing ${TARGET_HOME} directories and npm user prefix..."
mkdir -p "${TARGET_HOME}/.npm-global" "${TARGET_HOME}/.local/bin" "${TARGET_HOME}/projects"
chown -R "${TARGET_USER}:${TARGET_USER}" "${TARGET_HOME}"

run_as_user "npm config set prefix '${TARGET_HOME}/.npm-global'"

log "Installing Claude Code (native installer)..."
run_as_user "curl -fsSL https://claude.ai/install.sh | bash"

log "Installing Antigravity CLI (agy)..."
run_as_user "curl -fsSL https://antigravity.google/cli/install.sh | bash"

log "Installing OpenAI Codex CLI..."
run_as_user "export PATH=\"${TARGET_HOME}/.npm-global/bin:\$PATH\" && npm install -g @openai/codex"

# ---------------------------------------------------------------------------
# 7. tmux config, ai-update helper, and .bashrc integration
# ---------------------------------------------------------------------------
log "Writing ${TARGET_HOME}/.tmux.conf..."
cat > "${TARGET_HOME}/.tmux.conf" <<'EOF'
# Mouse support (scroll history, click panes, resize)
set -g mouse on

# Large scrollback buffer for long agent outputs
set -g history-limit 50000

# True color / 256-color terminal support
set -g default-terminal "screen-256color"
set -ga terminal-overrides ",xterm-256color:Tc"

# Start windows and panes at 1, not 0
set -g base-index 1
setw -g pane-base-index 1
set -g renumber-windows on

# Reduce escape delay for responsive CLI/editors
set -sg escape-time 10

# Intuitive split bindings
bind | split-window -h -c "#{pane_current_path}"
bind - split-window -v -c "#{pane_current_path}"

# Keep current path when creating new windows
bind c new-window -c "#{pane_current_path}"
EOF

log "Creating ${TARGET_HOME}/.local/bin/ai-update..."
cat > "${TARGET_HOME}/.local/bin/ai-update" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

echo "Updating Claude Code..."
if command -v claude >/dev/null 2>&1; then
  claude update || true
else
  curl -fsSL https://claude.ai/install.sh | bash
fi

echo "Updating Antigravity CLI (agy)..."
if command -v agy >/dev/null 2>&1; then
  agy update || true
else
  curl -fsSL https://antigravity.google/cli/install.sh | bash
fi

echo "Updating OpenAI Codex CLI..."
npm install -g @openai/codex@latest

echo "All AI CLI agents updated."
EOF
chmod +x "${TARGET_HOME}/.local/bin/ai-update"

BASHRC_FILE="${TARGET_HOME}/.bashrc"
touch "$BASHRC_FILE"

# Remove previous managed block if re-running for idempotency
if grep -q '^# >>> ai-agents-vps >>>$' "$BASHRC_FILE"; then
  sed -i '/^# >>> ai-agents-vps >>>$/,/^# <<< ai-agents-vps <<<$/d' "$BASHRC_FILE"
fi

cat >> "$BASHRC_FILE" <<'EOF'
# >>> ai-agents-vps >>>
export PATH="$HOME/.local/bin:$HOME/.npm-global/bin:$PATH"

# Auto-attach to persistent tmux session on interactive SSH logins
# (Skipped for scp/rsync/non-interactive commands and VS Code / Cursor Remote-SSH)
if [[ $- == *i* ]] \
  && [[ -n "${SSH_CONNECTION:-}" ]] \
  && [[ -z "${TMUX:-}" ]] \
  && [[ "${TERM_PROGRAM:-}" != "vscode" ]] \
  && [[ -z "${VSCODE_IPC_HOOK_CLI:-}" ]] \
  && command -v tmux >/dev/null 2>&1; then
  tmux new-session -A -s main
fi
# <<< ai-agents-vps <<<
EOF

chown -R "${TARGET_USER}:${TARGET_USER}" "${TARGET_HOME}"

# ---------------------------------------------------------------------------
# 8. Optional tools
# ---------------------------------------------------------------------------
if [[ "$WITH_TAILSCALE" == true ]]; then
  log "Installing Tailscale..."
  run_remote_script "https://tailscale.com/install.sh" sh
  warn "Run 'sudo tailscale up' to authenticate this server in your tailnet."
fi

if [[ "$WITH_CODE_SERVER" == true ]]; then
  log "Installing code-server (bound to 127.0.0.1:8080)..."
  run_remote_script "https://code-server.dev/install.sh" sh
  mkdir -p "${TARGET_HOME}/.config/code-server"
  if [[ ! -f "${TARGET_HOME}/.config/code-server/config.yaml" ]]; then
    CODE_PW=$(generate_password)
    cat > "${TARGET_HOME}/.config/code-server/config.yaml" <<EOF
bind-addr: 127.0.0.1:8080
auth: password
password: ${CODE_PW}
cert: false
EOF
  fi
  chown -R "${TARGET_USER}:${TARGET_USER}" "${TARGET_HOME}/.config/code-server"
  systemctl enable --now "code-server@${TARGET_USER}"
fi

# ---------------------------------------------------------------------------
# 9. SSH configuration (applied last so root login isn't altered mid-run)
# ---------------------------------------------------------------------------
rm -f /etc/ssh/sshd_config.d/99-ai-agents-hardening.conf
mkdir -p /etc/ssh/sshd_config.d

if [[ "$SSH_ONLY" == true ]]; then
  if [[ -s "${TARGET_HOME}/.ssh/authorized_keys" ]]; then
    log "Configuring SSH (--ssh-only: disabling password login; SSH keys verified)..."
    cat > /etc/ssh/sshd_config.d/01-ai-agents-ssh.conf <<'EOF'
PasswordAuthentication no
PermitRootLogin prohibit-password
EOF
  else
    warn "--ssh-only requested, but no SSH keys found in ${TARGET_HOME}/.ssh/authorized_keys — keeping password login enabled to prevent lockout."
    cat > /etc/ssh/sshd_config.d/01-ai-agents-ssh.conf <<'EOF'
PasswordAuthentication yes
KbdInteractiveAuthentication no
PermitRootLogin prohibit-password
EOF
  fi
else
  log "Configuring SSH (enabling password login for ${TARGET_USER}, protected by fail2ban)..."
  cat > /etc/ssh/sshd_config.d/01-ai-agents-ssh.conf <<'EOF'
PasswordAuthentication yes
KbdInteractiveAuthentication no
PermitRootLogin prohibit-password
EOF
fi

if sshd -t 2>/dev/null; then
  systemctl reload ssh.service 2>/dev/null || systemctl restart ssh.socket 2>/dev/null || systemctl reload sshd 2>/dev/null || true
else
  warn "sshd -t check failed; removing 01-ai-agents-ssh.conf to avoid lockout."
  rm -f /etc/ssh/sshd_config.d/01-ai-agents-ssh.conf
fi

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
PUBLIC_IP=$(curl -fsSL --max-time 3 https://ifconfig.co 2>/dev/null || hostname -I | awk '{print $1}')

if [[ -z "$PASSWORD_DISPLAY" ]]; then
  PASSWORD_DISPLAY="(unchanged — run with --reset-password to generate a new one)"
fi

cat <<EOF

====================================================================
 AI Agents VPS setup complete!
====================================================================
 User:         ${TARGET_USER} (sudo + docker enabled)
 Home / Data:  ${TARGET_HOME}
 Projects:     ${TARGET_HOME}/projects
 Agents:       claude, codex, agy (update anytime via: ai-update)

 --- Copy & send to user -------------------------------------------
 SSH:          ssh ${TARGET_USER}@${PUBLIC_IP}
 Login:        ${TARGET_USER}
 Password:     ${PASSWORD_DISPLAY}
 -------------------------------------------------------------------

 Next steps for the user:
   1. Connect via SSH and change password if desired (passwd)
      or add an SSH key (ssh-copy-id ${TARGET_USER}@${PUBLIC_IP}).

   2. Log in to personal AI subscriptions (one-time OAuth):
      claude
      codex
      agy

   3. SSH sessions auto-attach to tmux ('main').
      If connection drops, agents keep running in the background.
====================================================================
EOF
