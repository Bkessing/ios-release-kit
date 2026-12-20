#!/bin/bash
# One-time fix for the first HQ server (hq #434): rename the job-completed
# hook to .sh (the runner refuses other names) and add Docker + psql for jobs
# that use services:. Then restart every runner. Safe to run twice.
set -u
apt-get install -y -qq docker.io postgresql-client >/dev/null
for u in $(ls /home | grep '^hqr'); do usermod -aG docker "$u"; done
[ -f /usr/local/bin/hq-job-cleanup ] && mv /usr/local/bin/hq-job-cleanup /usr/local/bin/hq-job-cleanup.sh
sed -i 's#hq-job-cleanup$#hq-job-cleanup.sh#' /home/hqr*/runner/.env
for d in /home/hqr*/runner; do (cd "$d" && ./svc.sh stop >/dev/null && ./svc.sh start >/dev/null && echo "restarted $d"); done
echo "FIX DONE"
