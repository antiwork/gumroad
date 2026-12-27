#!/bin/bash
# Harness for copy_secrets.sh: runs the shipped script against a local credentials repo with
# the real git. Only `git lfs` and `sudo` are faked.
# Usage: ./copy_secrets_test.sh (on Linux: the script needs GNU cp and bash 4)
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

PASS=0; FAIL=0
ok()   { PASS=$((PASS + 1)); echo "  ok   $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL $1"; }

# The git stub logs each step and passes it to the real git. The first BAD_TIMES calls of
# BAD_STEP fail or hang instead. A hang leaves what a slow clone leaves: a folder with a part
# of the repo in it, and a child process that holds the connection. `lfs pull` records which
# objects the clone holds at that point ("?" marks one that was not downloaded).
mkdir -p "$WORK/bin"
REAL_GIT=$(command -v git)
export REAL_GIT CALLS="$WORK/calls" HUNG="$WORK/hung" OBJECTS="$WORK/objects"
cat > "$WORK/bin/git" <<'STUB'
#!/bin/bash
step=$1
[ "$1" = "-C" ] && step=$3
[ "$step" = "lfs" ] && step="lfs $4"
echo "$step" >> "$CALLS"
if [ "$step" = "${BAD_STEP:-}" ] && [ "$(grep -cx "$step" "$CALLS")" -le "$BAD_TIMES" ]; then
  if [ "$BAD_HOW" = "hang" ]; then
    [ "$step" = "clone" ] && mkdir -p "${!#}" && touch "${!#}/partial"
    sleep 60 &
    echo $! > "$HUNG"
    wait
    echo "nothing ended the hang" >> "$CALLS"
  fi
  exit 128
fi
case "$step" in
  "lfs pull") "$REAL_GIT" -C "$2" rev-list --objects --missing=print HEAD > "$OBJECTS"; exit ;;
  "lfs "*) exit 0 ;;
esac
exec "$REAL_GIT" "$@"
STUB
echo '#!/bin/bash' > "$WORK/bin/git-lfs"
cat > "$WORK/bin/sudo" <<'STUB'
#!/bin/bash
[ "$1" = "chown" ] || exec "$@"
STUB
chmod +x "$WORK/bin/"*

FILES="config/certs/ca.pem config/credentials.yml.enc config/credentials/production.yml.enc lib/GeoIP2-City.mmdb nomad/web.nomad"
(
  mkdir "$WORK/upstream" && cd "$WORK/upstream" || exit 1
  git init -q
  for file in $FILES; do
    mkdir -p "deployment/$(dirname "$file")"
    echo "content of $file" > "deployment/$file"
  done
  mkdir records
  echo "not for a deploy" > records/company.txt
  git add -A
  git -c user.name=t -c user.email=t@example.com commit -q -m fixture
  git config uploadpack.allowFilter true
) || { echo "could not make the fixture repo"; exit 1; }
unrelated_blob=$(git -C "$WORK/upstream" rev-parse HEAD:records/company.txt)

# run [env...]: runs copy_secrets the way the build scripts do, into an empty app folder.
run() {
  rm -rf "$WORK/app" "$HUNG" "$OBJECTS"
  mkdir "$WORK/app"
  : > "$CALLS"
  (cd "$WORK/app" && env PATH="$WORK/bin:$PATH" CREDENTIALS_REPO="file://$WORK/upstream" CREDENTIALS_FETCH_TIMEOUT=5 "$@" \
    bash -c "set -e; source '$ROOT/.buildkite/scripts/copy_secrets.sh'; copy_secrets; echo CALLER_WENT_ON" > "$WORK/out" 2>&1)
  STATUS=$?
}
clones() { grep -cx clone "$CALLS"; }
copied() { (cd "$WORK/app" && find . -type f | sed 's|^\./||' | sort | tr '\n' ' '); }
# All the files, with their content, and nothing else.
complete() {
  [ "$STATUS" -eq 0 ] && [ "$(copied)" = "$FILES " ] || return 1
  grep -q "nothing ended the hang" "$CALLS" && return 1
  for file in $FILES; do
    [ "$(cat "$WORK/app/$file")" = "content of $file" ] || return 1
  done
}
result() { echo "status=$STATUS clones=$(clones) copied=$(copied) $(cat "$WORK/out")"; }

run
complete && [ "$(clones)" -eq 1 ] \
  && ok "copies the listed files with one clone" || fail "plain run: $(result)"
grep -qx "?$unrelated_blob" "$OBJECTS" && [ "$(grep -c '^?' "$OBJECTS")" -eq 1 ] \
  && ok "downloads every file it needs and not the unrelated one" || fail "objects: $(cat "$OBJECTS")"

run BAD_STEP=clone BAD_HOW=hang BAD_TIMES=1
complete && [ "$(clones)" -eq 2 ] \
  && ok "a clone that hangs is ended and the next attempt succeeds" || fail "hanging clone: $(result)"
[ -s "$HUNG" ] && ! kill -0 "$(cat "$HUNG")" 2>/dev/null \
  && ok "the connection of the clone that hung is closed" || fail "the child of the hanging clone still runs"

run BAD_STEP=sparse-checkout BAD_HOW=fail BAD_TIMES=1
complete && [ "$(clones)" -eq 2 ] \
  && ok "a failed sparse checkout starts again from an empty folder" || fail "failed sparse checkout: $(result)"

run BAD_STEP="lfs pull" BAD_HOW=hang BAD_TIMES=1
complete && [ "$(clones)" -eq 2 ] \
  && ok "an LFS download that hangs starts again from an empty folder" || fail "hanging lfs pull: $(result)"

run BAD_STEP=clone BAD_HOW=fail BAD_TIMES=9
[ "$STATUS" -ne 0 ] && [ "$(clones)" -eq 3 ] && [ -z "$(copied)" ] && ! grep -q CALLER_WENT_ON "$WORK/out" \
  && ok "after 3 failed attempts it copies nothing and stops the build" || fail "three failures: $(result)"

echo
if [ "$FAIL" -eq 0 ]; then echo "PASSED=$PASS FAILED=0"; else echo "PASSED=$PASS FAILED=$FAIL"; exit 1; fi
