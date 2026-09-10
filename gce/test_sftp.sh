#!/usr/bin/env bash
# Prove the live SFTP server does what it claims. Needs sshpass.
#   HOST=1.2.3.4 ADMIN_PW=... BM101_PW=... ./test_sftp.sh
set -uo pipefail
: "${HOST:?set HOST}"; : "${ADMIN_PW:?}"; : "${BM101_PW:?}"
ADMIN_USER="${ADMIN_USER:-admin}"; BM101_USER="${BM101_USER:-bm101}"
command -v sshpass >/dev/null || { echo "install sshpass: brew install hudochenkov/sshpass/sshpass"; exit 2; }
OPT="-o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=$HOME/.ssh/known_hosts"
pass=0; fail=0
t(){ label="$1"; want="$2"; shift 2
  if "$@" >/tmp/sftp_out 2>&1; then got=ok; else got=denied; fi
  if [ "$got" = "$want" ]; then r=PASS; pass=$((pass+1)); else r="FAIL want $want"; fail=$((fail+1)); fi
  printf "%-46s %-8s %s\n" "$label" "$got" "$r"; }
sf(){ u="$1"; p="$2"; shift 2; printf '%s\n' "$@" | sshpass -p "$p" sftp $OPT -b - "$u@$HOST"; }
echo "probe" > /tmp/probe.txt
t "$BM101_USER uploads to censusfiles"      ok      sf "$BM101_USER" "$BM101_PW" "cd censusfiles" "put /tmp/probe.txt probe.txt"
t "$ADMIN_USER reads it back"               ok      sf "$ADMIN_USER" "$ADMIN_PW" "get /censusfiles/probe.txt /tmp/back.txt"
t "$ADMIN_USER writes to results"           ok      sf "$ADMIN_USER" "$ADMIN_PW" "cd results" "put /tmp/probe.txt result.txt"
t "$BM101_USER reads results"               ok      sf "$BM101_USER" "$BM101_PW" "get /results/result.txt /tmp/r.txt"
t "$BM101_USER WRITE to results denied"     denied  sf "$BM101_USER" "$BM101_PW" "cd results" "put /tmp/probe.txt hack.txt"
t "$BM101_USER DELETE in results denied"    denied  sf "$BM101_USER" "$BM101_PW" "rm /results/result.txt"
t "$BM101_USER cannot escape the chroot"    denied  sf "$BM101_USER" "$BM101_PW" "get /etc/passwd /tmp/p.txt"
t "wrong password refused"                  denied  sf "$BM101_USER" "definitely-not-it" "ls"
t "shell access refused"                    denied  sshpass -p "$ADMIN_PW" ssh $OPT -o BatchMode=no "$ADMIN_USER@$HOST" "id"
t "$ADMIN_USER cleans up"                   ok      sf "$ADMIN_USER" "$ADMIN_PW" "rm /censusfiles/probe.txt" "rm /results/result.txt"
echo; echo "PASS $pass  FAIL $fail"
exit $([ "$fail" -eq 0 ] && echo 0 || echo 1)
