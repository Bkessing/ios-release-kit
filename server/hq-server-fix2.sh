#!/bin/bash
# Fix 2 for the first HQ server (hq #434): the job-completed hook must never
# fail (the runner runs it with bash -e, and pkill exits 1 when nothing matches).
cat > /usr/local/bin/hq-job-cleanup.sh <<'HOOK'
#!/bin/bash
rm -rf "${RUNNER_TEMP:?}"/* 2>/dev/null || true
pkill -u "$(id -un)" -f '(^|/)claude( |$)' 2>/dev/null || true
exit 0
HOOK
chmod 755 /usr/local/bin/hq-job-cleanup.sh
echo "FIX 2 DONE"
