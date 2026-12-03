#!/bin/bash
# HQ server setup (hq #434). Ubuntu 24.04 on a DigitalOcean droplet, run as root.
# It turns the box into the company's Linux job machine: GitHub Actions
# self-hosted runners for hq, bk-dashboard and factory-floor. Self-hosted runs
# cost no Actions minutes. No secret is stored here: each run gets its tokens
# from GitHub at job time, the same as on GitHub's own machines.
#
# Normally started by the droplet's "user data" box, which sets the three
# runner registration tokens (they expire 1 hour after you copy them):
#   HQ_TOKEN=... DASH_TOKEN=... FLOOR_TOKEN=... bash hq-server-setup.sh
# Re-running is safe: finished steps are skipped. Log: /var/log/hq-setup.log
set -uo pipefail
exec > >(tee -a /var/log/hq-setup.log) 2>&1
echo "=== hq-server-setup $(date -u +%FT%TZ) ==="
[ "$(id -u)" = 0 ] || { echo "run as root"; exit 1; }
export DEBIAN_FRONTEND=noninteractive
LABEL="linux-selfhosted"

# repo|token var|runner count
REPOS="hq|HQ_TOKEN|3 bk-dashboard|DASH_TOKEN|1 factory-floor|FLOOR_TOKEN|1"

step() { echo; echo "--- $*"; }

step "swap (8 GB) so a big build can't kill the box"
if ! swapon --show | grep -q /swapfile; then
  fallocate -l 8G /swapfile && chmod 600 /swapfile && mkswap /swapfile >/dev/null && swapon /swapfile
  grep -q /swapfile /etc/fstab || echo "/swapfile none swap sw 0 0" >> /etc/fstab
fi

step "packages"
apt-get update -qq
apt-get install -y -qq git jq curl wget ca-certificates gnupg unzip zip rsync sqlite3 \
  build-essential pkg-config python3 python3-pip python3-venv ffmpeg imagemagick \
  libcurl4-openssl-dev libxml2-dev libncurses-dev libsqlite3-dev binutils libedit-dev \
  tzdata unattended-upgrades fail2ban ufw docker.io postgresql-client >/dev/null || echo "WARN: some packages failed"

step "Node 22"
if ! command -v node >/dev/null; then
  curl -fsSL https://deb.nodesource.com/setup_22.x | bash - >/dev/null && apt-get install -y -qq nodejs >/dev/null
fi
node --version

step "GitHub CLI"
if ! command -v gh >/dev/null; then
  mkdir -p -m 755 /etc/apt/keyrings
  curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg -o /etc/apt/keyrings/githubcli.gpg
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli.gpg] https://cli.github.com/packages stable main" \
    > /etc/apt/sources.list.d/github-cli.list
  apt-get update -qq && apt-get install -y -qq gh >/dev/null
fi

step "Swift (game rules tests run on Linux)"
SWIFT_VER="6.1.2"
if ! command -v swift >/dev/null; then
  T="swift-${SWIFT_VER}-RELEASE-ubuntu24.04"
  if curl -fsSL -o /tmp/swift.tgz "https://download.swift.org/swift-${SWIFT_VER}-release/ubuntu2404/swift-${SWIFT_VER}-RELEASE/${T}.tar.gz"; then
    mkdir -p /opt/swift && tar xzf /tmp/swift.tgz -C /opt/swift --strip-components=1 && rm /tmp/swift.tgz
    ln -sf /opt/swift/usr/bin/* /usr/local/bin/ 2>/dev/null
  else
    echo "WARN: Swift download failed; Linux Swift tests will fail until fixed"
  fi
fi
swift --version 2>/dev/null | head -1

step "Playwright Chromium (videos, dashboard checks)"
if [ ! -d /opt/pw-browsers ]; then
  PLAYWRIGHT_BROWSERS_PATH=/opt/pw-browsers npx -y playwright@1.49.1 install --with-deps chromium >/dev/null 2>&1 \
    && chmod -R a+rX /opt/pw-browsers || echo "WARN: Playwright install failed"
fi

step "security: firewall (SSH only), no password SSH, automatic security updates"
ufw allow OpenSSH >/dev/null; ufw --force enable >/dev/null
sed -i 's/^#\?PasswordAuthentication.*/PasswordAuthentication no/' /etc/ssh/sshd_config
systemctl reload ssh 2>/dev/null || systemctl reload sshd 2>/dev/null
dpkg-reconfigure -f noninteractive unattended-upgrades >/dev/null 2>&1
cat > /etc/apt/apt.conf.d/52hq-reboot <<'EOF'
Unattended-Upgrade::Automatic-Reboot "true";
Unattended-Upgrade::Automatic-Reboot-Time "10:00";
EOF
timedatectl set-timezone UTC

step "GitHub Actions runner download"
VER=$(curl -fsSL https://api.github.com/repos/actions/runner/releases/latest | jq -r .tag_name | sed 's/^v//')
[ -n "$VER" ] && [ "$VER" != null ] || VER="2.329.0"
TGZ="/tmp/actions-runner-${VER}.tgz"
[ -f "$TGZ" ] || curl -fsSL -o "$TGZ" "https://github.com/actions/runner/releases/download/v${VER}/actions-runner-linux-x64-${VER}.tar.gz"
echo "runner $VER"

# After each job: clear the job's temp and kill anything it left running.
cat > /usr/local/bin/hq-job-cleanup.sh <<'EOF'
#!/bin/bash
# The runner runs this with bash -e: every line must succeed even when there
# is nothing to clean (pkill exits 1 when no process matches).
rm -rf "${RUNNER_TEMP:?}"/* 2>/dev/null || true
pkill -u "$(id -un)" -f '(^|/)claude( |$)' 2>/dev/null || true
exit 0
EOF
chmod 755 /usr/local/bin/hq-job-cleanup.sh

n=0; FAILED=""
for entry in $REPOS; do
  IFS='|' read -r REPO TOKVAR COUNT <<< "$entry"
  TOKEN="${!TOKVAR:-}"
  for i in $(seq 1 "$COUNT"); do
    n=$((n+1)); U="hqr${n}"; D="/home/$U/runner"
    step "runner $n: $REPO #$i (user $U)"
    if [ -f "$D/.runner" ]; then echo "already registered"; continue; fi
    if [ -z "$TOKEN" ]; then echo "no $TOKVAR given; skipped"; FAILED="$FAILED $REPO"; continue; fi
    id "$U" >/dev/null 2>&1 || useradd -m -s /bin/bash "$U"
    usermod -aG docker "$U"   # jobs with services: (e.g. a Postgres test DB) need Docker
    H="/home/$U"
    sudo -u "$U" mkdir -p "$D" "$H/.npm-global" "$H/toolcache"
    tar xzf "$TGZ" -C "$D" && chown -R "$U:$U" "$D"
    cat > "$D/.env" <<EOF
PATH=$H/.npm-global/bin:/usr/local/bin:/usr/bin:/bin
NPM_CONFIG_PREFIX=$H/.npm-global
AGENT_TOOLSDIRECTORY=$H/toolcache
RUNNER_TOOL_CACHE=$H/toolcache
PLAYWRIGHT_BROWSERS_PATH=/opt/pw-browsers
ACTIONS_RUNNER_HOOK_JOB_COMPLETED=/usr/local/bin/hq-job-cleanup.sh
EOF
    chown "$U:$U" "$D/.env"
    if sudo -u "$U" bash -c "cd '$D' && ./config.sh --unattended --replace --url 'https://github.com/Bkessing/$REPO' \
         --token '$TOKEN' --name 'hq-server-$n' --labels '$LABEL' --work _work" ; then
      (cd "$D" && ./svc.sh install "$U" >/dev/null && ./svc.sh start >/dev/null) && echo "runner $n online"
    else
      echo "ERROR: registration failed for $REPO (token expired? copy a fresh one)"; FAILED="$FAILED $REPO"
    fi
  done
done

echo
echo "=== done $(date -u +%FT%TZ) ==="
if [ -n "$FAILED" ]; then echo "NOT registered:$FAILED"; else echo "All runners registered with label $LABEL."; fi
