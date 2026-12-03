#!/bin/bash
# Add more hq runners to the HQ server (hq #434). Run as root:
#   curl -sL <link> | bash
# It asks for ONE hq runner registration token (GitHub > hq > Settings >
# Actions > Runners > New self-hosted runner > the --token value). Typed
# input is hidden. Adds hq runners until hq has HQ_TARGET (default 6).
set -uo pipefail
HQ_TARGET="${HQ_TARGET:-6}"; LABEL="linux-selfhosted"
have=$(ls -d /home/hqr*/runner 2>/dev/null | while read -r d; do grep -q '"gitHubUrl": *"https://github.com/Bkessing/hq"' "$d/.runner" 2>/dev/null && echo x; done | wc -l)
[ "$have" -gt 0 ] || have=3   # setup made 3; guard if the .runner format differs
need=$((HQ_TARGET - have)); echo "hq runners now: $have, target: $HQ_TARGET"
[ "$need" -gt 0 ] || { echo "nothing to add"; exit 0; }
printf "hq runner token: "; read -rs TOKEN < /dev/tty; echo
[ -n "$TOKEN" ] || { echo "no token"; exit 1; }
TGZ=$(ls -t /tmp/actions-runner-*.tgz 2>/dev/null | head -1)
if [ -z "$TGZ" ]; then
  VER=$(curl -fsSL https://api.github.com/repos/actions/runner/releases/latest | jq -r .tag_name | sed 's/^v//')
  TGZ="/tmp/actions-runner-${VER}.tgz"
  curl -fsSL -o "$TGZ" "https://github.com/actions/runner/releases/download/v${VER}/actions-runner-linux-x64-${VER}.tar.gz"
fi
n=$(ls -d /home/hqr* 2>/dev/null | sed 's#.*/hqr##' | sort -n | tail -1); n=${n:-0}
for _ in $(seq 1 "$need"); do
  n=$((n+1)); U="hqr$n"; H="/home/$U"; D="$H/runner"
  useradd -m -s /bin/bash "$U" 2>/dev/null; usermod -aG docker "$U" 2>/dev/null
  sudo -u "$U" mkdir -p "$D" "$H/.npm-global" "$H/toolcache"
  tar xzf "$TGZ" -C "$D" && chown -R "$U:$U" "$D"
  cp /home/hqr1/runner/.env "$D/.env" && sed -i "s#/home/hqr1/#$H/#g" "$D/.env" && chown "$U:$U" "$D/.env"
  if sudo -u "$U" bash -c "cd '$D' && ./config.sh --unattended --replace --url https://github.com/Bkessing/hq --token '$TOKEN' --name hq-server-$n --labels $LABEL --work _work" >/dev/null; then
    (cd "$D" && ./svc.sh install "$U" >/dev/null && ./svc.sh start >/dev/null) && echo "hq-server-$n online"
  else echo "hq-server-$n FAILED (token expired or mistyped?)"; fi
done
echo "ADD RUNNERS DONE"
