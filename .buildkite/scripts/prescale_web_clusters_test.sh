#!/bin/bash
# Harness for prescale_web_clusters.sh: runs the shipped script against a stub `aws`
# whose answers each case sets, and checks the calls it makes and that it never fails.
# Usage: ./prescale_web_clusters_test.sh
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

PASS=0; FAIL=0
ok()   { PASS=$((PASS + 1)); echo "  ok   $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL $1"; }

# The stub answers describe-auto-scaling-groups from SIZES_<asg> ("desired max", or
# FAIL). It fails update-auto-scaling-group for the ASG named in SET_FAIL, logs each
# update as "<asg> <min>", and records the resulting ASG in $WORK/asg_<asg>
# ("desired min max") so a case can replay a scale-in against it. Any other call or argument, a read
# without the query and output the script parses, or a call whose time limits could
# let it run past 60 s, is logged and fails.
mkdir -p "$WORK/bin"
cat > "$WORK/bin/aws" <<'STUB'
#!/bin/bash
unsupported() {
  echo "UNSUPPORTED $*" >> "$CALLS"
  echo "unsupported aws call: $*" >&2
  exit 2
}
call="$1 $2"
[ $# -ge 2 ] && shift 2 || unsupported "$@"
asg="" minsize="" query="" output="" connect="" read_timeout=""
while [ $# -gt 0 ]; do
  case "$call $1" in
    "autoscaling "*" --cli-connect-timeout") connect=$2 ;;
    "autoscaling "*" --cli-read-timeout") read_timeout=$2 ;;
    "autoscaling describe-auto-scaling-groups --auto-scaling-group-names") asg=$2 ;;
    "autoscaling describe-auto-scaling-groups --query") query=$2 ;;
    "autoscaling describe-auto-scaling-groups --output") output=$2 ;;
    "autoscaling update-auto-scaling-group --auto-scaling-group-name") asg=$2 ;;
    "autoscaling update-auto-scaling-group --min-size") minsize=$2 ;;
    *) unsupported "$call" "$@" ;;
  esac
  shift 2
done
[[ "$connect" =~ ^[1-9][0-9]*$ && "$read_timeout" =~ ^[1-9][0-9]*$ && "${AWS_MAX_ATTEMPTS:-}" =~ ^[1-9][0-9]*$ ]] \
  && [ $((AWS_MAX_ATTEMPTS * (connect + read_timeout))) -le 60 ] \
  || unsupported "$call without time limits that keep it to 60 s"
[ -n "${AWS_HANG:-}" ] && sleep 60
case "$call" in
  "autoscaling describe-auto-scaling-groups")
    [ -n "$asg" ] && [ "$query" = "AutoScalingGroups[0].[DesiredCapacity,MaxSize]" ] && [ "$output" = "text" ] \
      || unsupported "$call --query '$query' --output '$output'"
    var="SIZES_${asg//-/_}"
    sizes=${!var:-}
    [ "$sizes" = "FAIL" ] && { echo "AccessDenied" >&2; exit 255; }
    printf '%s\n' "$sizes" ;;
  "autoscaling update-auto-scaling-group")
    [ -n "$asg" ] && [[ "$minsize" =~ ^[0-9]+$ ]] || unsupported "$call without a group and a min-size"
    [ "${SET_FAIL:-}" = "$asg" ] && { echo "ValidationError" >&2; exit 255; }
    echo "$asg $minsize" >> "$CALLS"
    var="SIZES_${asg//-/_}"
    read -r capacity max <<< "${!var}"
    # A scale-out that landed after the script's read. AWS lifts desired to a larger min-size.
    capacity=${SCALED_OUT_TO:-$capacity}
    [ "$minsize" -le "$max" ] || { echo "ValidationError" >&2; exit 255; }
    [ "$capacity" -ge "$minsize" ] || capacity=$minsize
    echo "$capacity $minsize $max" > "$(dirname "$CALLS")/asg_$asg" ;;
  *) unsupported "$call" ;;
esac
STUB
# Pins the release baseline the way the main-branch steps do; nothing else is needed here.
cat > "$WORK/bin/buildkite-agent" <<'STUB'
#!/bin/bash
[ "$1 $2" = "meta-data exists" ] && exit 100
exit 0
STUB
chmod +x "$WORK/bin/aws" "$WORK/bin/buildkite-agent"

# run [dir] [env...]: runs the script from dir (default: this repo) on a non-main branch
# unless the env given says otherwise.
run() {
  local dir="${1:-$ROOT}"
  shift || true
  export CALLS="$WORK/calls"
  : > "$CALLS"
  (cd "$dir" && env PATH="$WORK/bin:$PATH" BUILDKITE_BRANCH=test "$@" bash .buildkite/scripts/prescale_web_clusters.sh > "$WORK/out" 2>&1)
  STATUS=$?
}

blue=SIZES_production_web_cluster_blue_asg
green=SIZES_production_web_cluster_green_asg
both_raised="$(printf 'production-web-cluster-blue-asg 14\nproduction-web-cluster-green-asg 14')"

echo "prescale_web_clusters.sh"

export "$blue=7	14" "$green=7	14"; unset SET_FAIL
run
[ "$STATUS" -eq 0 ] && [ "$(cat "$WORK/calls")" = "$both_raised" ] \
  && ok "doubles both clusters from their usual 7 to 14, by pinning min-size to 14" || fail "doubles both clusters from their usual 7 to 14: $(cat "$WORK/calls")"

export "$blue=10	14" "$green=9	14"
run
[ "$STATUS" -eq 0 ] && [ "$(cat "$WORK/calls")" = "$both_raised" ] \
  && ok "caps the doubling at 14, as scale_up_clusters does" || fail "caps the doubling at the max: $(cat "$WORK/calls")"

# gumroad-private#4859: target tracking's scale-in alarm was already in ALARM when the
# pre-scale raised desired from 7 to 14 and set it back to 7 eleven seconds later; with
# OldestInstance that removed every serving instance. AWS never takes desired below
# min-size, so replay that scale-in against the ASG the script left behind: it must
# not drop either cluster below 14.
scale_in_floor() { # asg: the capacity an ASG ends at when target tracking asks for 7
  local desired minsize max
  read -r desired minsize max < "$WORK/asg_$1"
  [ 7 -lt "$minsize" ] && echo "$minsize" || echo 7
}
rm -f "$WORK"/asg_*
export "$blue=7	14" "$green=7	14"
run
[ "$STATUS" -eq 0 ] \
  && [ "$(scale_in_floor production-web-cluster-blue-asg)" = 14 ] \
  && [ "$(scale_in_floor production-web-cluster-green-asg)" = 14 ] \
  && ok "a scale-in to 7 right after the pre-scale cannot drop either cluster below 14" \
  || fail "scale-in after pre-scale: $(cat "$WORK"/asg_* 2>&1)"

export "$blue=7	20" "$green=10	20"
run
[ "$STATUS" -eq 0 ] && [ "$(cat "$WORK/calls")" = "$both_raised" ] \
  && ok "still stops at 14 when the ASGs allow more" || fail "stops at 14 with a higher max: $(cat "$WORK/calls")"

rm -f "$WORK"/asg_*
run "$ROOT" SCALED_OUT_TO=16
[ "$STATUS" -eq 0 ] && [ "$(cat "$WORK/asg_production-web-cluster-blue-asg")" = "16 14 20" ] \
  && ok "does not undo a scale-out that lands between its read and its write" || fail "undid a scale-out: $(cat "$WORK"/asg_*)"

export "$blue=17	20" "$green=14	20"
run
[ "$STATUS" -eq 0 ] && [ ! -s "$WORK/calls" ] \
  && ok "leaves clusters already past 14 alone" || fail "clusters past 14: $(cat "$WORK/calls")"

export "$blue=7	10" "$green=7	14"
run
[ "$STATUS" -eq 0 ] && [ "$(cat "$WORK/calls")" = "$(printf 'production-web-cluster-blue-asg 10\nproduction-web-cluster-green-asg 14')" ] \
  && ok "never asks for more than an ASG's max" || fail "a max below 14: $(cat "$WORK/calls")"

export "$blue=14	14" "$green=14	14"
run
[ "$STATUS" -eq 0 ] && [ ! -s "$WORK/calls" ] \
  && ok "leaves clusters already at their max alone, so a running deploy is untouched" || fail "leaves full clusters alone: $(cat "$WORK/calls")"

export "$blue=4	20" "$green=7	14"
run
[ "$STATUS" -eq 0 ] && [ "$(cat "$WORK/calls")" = "$(printf 'production-web-cluster-blue-asg 8\nproduction-web-cluster-green-asg 14')" ] \
  && ok "doubles a small cluster to less than 14, as scale_up_clusters does" || fail "doubling below 14: $(cat "$WORK/calls")"

export "$blue=FAIL" "$green=7	14"
run
[ "$STATUS" -eq 0 ] && [ "$(cat "$WORK/calls")" = "production-web-cluster-green-asg 14" ] && grep -q "could not read production-web-cluster-blue-asg" "$WORK/out" \
  && ok "a failed read skips that cluster, raises the other and exits 0" || fail "a failed read: $(cat "$WORK/calls")"

export "$blue=7	14" "$green=7	14"; export SET_FAIL=production-web-cluster-blue-asg
run
[ "$STATUS" -eq 0 ] && [ "$(cat "$WORK/calls")" = "production-web-cluster-green-asg 14" ] && grep -q "could not raise production-web-cluster-blue-asg" "$WORK/out" \
  && ok "a failed raise is reported, the other cluster is raised and the step exits 0" || fail "a failed raise: $(cat "$WORK/calls")"
unset SET_FAIL

export "$blue=None	None" "$green=0	14"
run
[ "$STATUS" -eq 0 ] && [ ! -s "$WORK/calls" ] \
  && ok "unexpected or zero sizes change nothing" || fail "unexpected sizes: $(cat "$WORK/calls")"

if command -v timeout >/dev/null 2>&1; then
  export "$blue=7	14" "$green=7	14"
  started=$SECONDS
  run "$ROOT" AWS_HANG=1 PRESCALE_DEADLINE_SECONDS=2
  [ "$STATUS" -eq 0 ] && [ $((SECONDS - started)) -lt 20 ] && [ ! -s "$WORK/calls" ] && grep -q "stopped after 2 s" "$WORK/out" \
    && ok "a stalled step stops at its own deadline and exits 0" || fail "deadline: $((SECONDS - started)) s, $(cat "$WORK/out")"
else
  echo "  skip a stalled step stops at its own deadline (no timeout command here; CI runs it)"
fi

# On main the step goes through skip_if_production_noop, so it needs a repo with a
# release tag and an origin to fetch it from. The scripts are copied in uncommitted, so
# only each case's own commit is in the diff.
git init -q --bare "$WORK/origin.git"
git clone -q "$WORK/origin.git" "$WORK/repo" 2>/dev/null
(
  cd "$WORK/repo" || exit 1
  git config user.email t@example.com; git config user.name t
  mkdir -p app/models docs
  echo 'class Product; end' > app/models/product.rb
  git add -A && git commit -q -m released
  git tag v2026.10.08.1
  git push -q origin HEAD:main --tags
  mkdir -p .buildkite/scripts
  cp "$ROOT/.buildkite/scripts/prescale_web_clusters.sh" "$ROOT/.buildkite/scripts/deploy_relevance.sh" .buildkite/scripts/
)
on_main_commit() {
  (
    cd "$WORK/repo" || exit 1
    git reset -q --hard v2026.10.08.1
    echo "$2" > "$1"
    git add "$1" && git commit -q -m "$1"
    git rev-parse HEAD
  )
}

export "$blue=7	14" "$green=7	14"
run "$WORK/repo" BUILDKITE_BRANCH=main BUILDKITE_COMMIT="$(on_main_commit docs/notes.md notes)"
[ "$STATUS" -eq 0 ] && [ ! -s "$WORK/calls" ] && grep -q "nothing to deploy" "$WORK/out" \
  && ok "on main, a build with nothing to deploy makes no AWS call" || fail "main no-op build: $(cat "$WORK/calls") $(cat "$WORK/out")"

run "$WORK/repo" BUILDKITE_BRANCH=main BUILDKITE_COMMIT="$(on_main_commit app/models/product.rb 'class Product; def x; end; end')"
[ "$STATUS" -eq 0 ] && [ "$(cat "$WORK/calls")" = "$both_raised" ] \
  && ok "on main, a build that deploys raises both clusters" || fail "main deployable build: $(cat "$WORK/calls") $(cat "$WORK/out")"

echo
if [ "$FAIL" -eq 0 ]; then echo "PASSED=$PASS FAILED=0"; else echo "PASSED=$PASS FAILED=$FAIL"; exit 1; fi
