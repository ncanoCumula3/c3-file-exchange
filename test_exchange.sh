#!/usr/bin/env bash
# Permission suite for the file exchange. Run against a local server or the live one.
#
#   ./test_exchange.sh                      # starts a local server on 18931 and tests it
#   BASE=https://... ADMIN_PW=... BM101_PW=... ./test_exchange.sh   # tests a running service
#
# Note for anyone editing this: the shell here is zsh, which does NOT word split an
# unquoted variable. Do not collect curl flags in a variable like A="-u user:pw" and
# pass $A; it arrives as a single argument and every request comes back 401, which
# reads as a broken credential. Pass -u inline.
set -uo pipefail
BASE="${BASE:-}"; ADMIN_PW="${ADMIN_PW:-TestAdminPw123456}"; BM101_PW="${BM101_PW:-TestBm101Pw123456}"
ADMIN_U="${ADMIN_U:-admin}"; BM101_U="${BM101_U:-bm101}"
if [ -z "$BASE" ]; then
  export DATA_ROOT="${DATA_ROOT:-$(mktemp -d)}" PORT=18931 ADMIN_PASSWORD="$ADMIN_PW" BM101_PASSWORD="$BM101_PW"
  python server.py >/tmp/exchange_test.log 2>&1 & SRV=$!; sleep 5; BASE=http://127.0.0.1:18931
fi
tmp=$(mktemp); echo probe > "$tmp"; pass=0; fail=0
# 403 from the app, 405 from Cloudflare. Both mean the write did not happen.
run_blocked(){ label="$1"; shift
  got=$(curl -s -o /dev/null -w '%{http_code}' "$@")
  if [ "$got" = "403" ] || [ "$got" = "405" ]; then r=PASS; pass=$((pass+1)); else r="FAIL want 403 or 405"; fail=$((fail+1)); fi
  printf "%-44s %-5s %s\n" "$label" "$got" "$r"; }
run(){ want="$1"; label="$2"; shift 2
  got=$(curl -s -o /dev/null -w '%{http_code}' "$@")
  if [ "$got" = "$want" ]; then r=PASS; pass=$((pass+1)); else r="FAIL want $want"; fail=$((fail+1)); fi
  printf "%-44s %-5s %s\n" "$label" "$got" "$r"; }
curl -s -o /dev/null -u "$ADMIN_U:$ADMIN_PW" -T "$tmp" "$BASE/results/seed.txt"
run 401 "anonymous /censusfiles"                  "$BASE/censusfiles/"
run 401 "wrong password"                          -u "$ADMIN_U:nope" "$BASE/censusfiles/"
run 200 "admin lists /censusfiles"                -u "$ADMIN_U:$ADMIN_PW" "$BASE/censusfiles/"
run 200 "bm101 lists /censusfiles"                -u "$BM101_U:$BM101_PW" "$BASE/censusfiles/"
run 201 "bm101 uploads to /censusfiles"           -u "$BM101_U:$BM101_PW" -T "$tmp" "$BASE/censusfiles/probe.txt"
run 204 "bm101 deletes own file /censusfiles"     -u "$BM101_U:$BM101_PW" -X DELETE "$BASE/censusfiles/probe.txt"
run 200 "bm101 reads a file in /results"          -u "$BM101_U:$BM101_PW" "$BASE/results/seed.txt"
run 200 "bm101 lists /results"                    -u "$BM101_U:$BM101_PW" "$BASE/results/"
run 403 "bm101 PUT into /results BLOCKED"         -u "$BM101_U:$BM101_PW" -T "$tmp" "$BASE/results/hack.txt"
run 403 "bm101 DELETE in /results BLOCKED"        -u "$BM101_U:$BM101_PW" -X DELETE "$BASE/results/seed.txt"
run_blocked "bm101 MKCOL in /results BLOCKED"         -u "$BM101_U:$BM101_PW" -X MKCOL "$BASE/results/sub"
run_blocked "bm101 MOVE in /results BLOCKED"          -u "$BM101_U:$BM101_PW" -X MOVE -H "Destination: $BASE/results/x.txt" "$BASE/results/seed.txt"
run_blocked "bm101 COPY in /results BLOCKED"          -u "$BM101_U:$BM101_PW" -X COPY -H "Destination: $BASE/results/y.txt" "$BASE/results/seed.txt"
run 201 "admin uploads to /results"               -u "$ADMIN_U:$ADMIN_PW" -T "$tmp" "$BASE/results/result_probe.txt"
run 204 "admin deletes in /results"               -u "$ADMIN_U:$ADMIN_PW" -X DELETE "$BASE/results/result_probe.txt"
# PROPFIND is 207 locally and 405 against Render, because Cloudflare refuses the
# verb before it reaches the app. Accept both and say which one happened, rather
# than failing a suite for a platform limitation that is documented in the README.
code=$(curl -s -o /dev/null -w '%{http_code}' -u "$ADMIN_U:$ADMIN_PW" -X PROPFIND -H "Depth: 1" "$BASE/censusfiles/")
if [ "$code" = "207" ]; then printf "%-44s %-5s %s\n" "admin PROPFIND (WebDAV reachable)" "$code" "PASS"; pass=$((pass+1))
elif [ "$code" = "405" ]; then printf "%-44s %-5s %s\n" "admin PROPFIND blocked by edge" "$code" "KNOWN (no drive mount)"
else printf "%-44s %-5s %s\n" "admin PROPFIND" "$code" "FAIL"; fail=$((fail+1)); fi
run 401 "traversal to /etc/passwd refused"        "$BASE/censusfiles/../../etc/passwd"
curl -s -o /dev/null -u "$ADMIN_U:$ADMIN_PW" -X DELETE "$BASE/results/seed.txt"
echo; echo "PASS $pass  FAIL $fail"
[ -n "${SRV:-}" ] && kill $SRV 2>/dev/null
exit $([ "$fail" -eq 0 ] && echo 0 || echo 1)
