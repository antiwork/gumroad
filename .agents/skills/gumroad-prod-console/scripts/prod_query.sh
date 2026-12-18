#!/bin/bash
# Execute read-only Ruby code via rails runner in a production console
# container: an allocation of the `console` Nomad job, never a blue/green host
# serving shoppers.
# Usage:
#   ./prod_query.sh 'puts User.count'
#   ./prod_query.sh path/to/script.rb
#   echo 'puts User.count' | ./prod_query.sh
set -e

# Load optional local overrides (self-hosters point this at their own infra).
[ -f "$HOME/.config/gumroad-prod-console.env" ] && . "$HOME/.config/gumroad-prod-console.env"

# Gumroad defaults — override via env or ~/.config/gumroad-prod-console.env.
: "${PROD_BASTION:=bastion-production.gumroad.net}"
# Resolved by the bastion, which forwards the Nomad API to this script.
: "${PROD_NOMAD_ADDR:=rpc.nomad.service.consul:4646}"
: "${PROD_CONSOLE_JOB:=console}"
: "${PROD_CONSOLE_TASK:=console}"
: "${PROD_DB_HOST_VAR:=DATABASE_WORKER_REPLICA1_HOST}"
: "${PROD_SSH_CONTROL_PATH:=$HOME/.ssh/cm-gr-%C}"
# Key the cache file by discovery scope. A cached allocation only means
# something for the bastion/Nomad/job combination that selected it; a shared
# file would let a config change reuse an allocation outside the new scope.
cache_scope=$(printf '%s' "$PROD_BASTION|$PROD_NOMAD_ADDR|$PROD_CONSOLE_JOB|$PROD_CONSOLE_TASK" | cksum | cut -d' ' -f1)
: "${PROD_IP_CACHE:=$HOME/.cache/gumroad-prod-console/last_ip.list.$cache_scope}"
: "${PROD_IP_CACHE_TTL:=600}"
# A console this busy is used only when no other is free: load average, plus 2 for each query
# running or waiting (one blocked on MySQL adds no load).
: "${PROD_MAX_LOAD:=4}"
# Seconds one query may run. Enforced in the container: killing this script leaves the remote
# process running, and abandoned ones pile up until the console runs out of CPU and memory.
: "${PROD_QUERY_TIMEOUT:=290}"
# Just under JOB_LIMIT in prod_runner_loop.rb, so our limit and its message win. A longer query
# gets its own process instead.
RUNNER_LOOP_MAX_TIMEOUT=290
if [[ ! "$PROD_QUERY_TIMEOUT" =~ ^[1-9][0-9]*$ || ! "$PROD_MAX_LOAD" =~ ^[1-9][0-9]*$ ]]; then
  echo "Error: PROD_QUERY_TIMEOUT and PROD_MAX_LOAD must be whole numbers above 0." >&2
  exit 1
fi
if [[ ! "$PROD_CONSOLE_TASK" =~ ^[A-Za-z0-9_-]+$ ]]; then
  echo "Error: PROD_CONSOLE_TASK must be a Nomad task name." >&2
  exit 1
fi

# Extra ssh flags. Must stay flags on the `ssh` binary — `timeout` cannot
# execute a shell function (it would 127 every probe).
#
# The ControlPath keeps ssh's %C token (hash of local host, remote host, port,
# user): mux reuse keys on the socket path alone, so a fixed name would let a
# changed PROD_BASTION silently reuse the master to the old bastion.
#
# ServerAlive* bounds a dead master: without it, a network change or laptop
# sleep leaves a half-dead socket that every later ssh attaches to and hangs
# on (kernel TCP keepalive takes ~2h). With it, the master kills itself in
# ~30s and ControlMaster=auto builds a fresh one.
SSH_MUX_OPTS=(
  -o ControlMaster=auto
  -o "ControlPath=$PROD_SSH_CONTROL_PATH"
  -o ControlPersist=8h
  -o ServerAliveInterval=15
  -o ServerAliveCountMax=2
)

if command -v timeout >/dev/null 2>&1; then
  probe_timeout() { timeout "$@"; }
elif command -v gtimeout >/dev/null 2>&1; then
  probe_timeout() { gtimeout "$@"; }
else
  probe_timeout() {
    local dur=$1; shift
    "$@" & local pid=$!
    # Detached from stdout: its sleep outlives it and would hold a caller's $(...) open.
    ( sleep "$dur"; kill -TERM "$pid" 2>/dev/null ) >/dev/null 2>&1 & local watcher=$!
    disown "$watcher" 2>/dev/null
    wait "$pid" 2>/dev/null; local rc=$?
    kill -TERM "$watcher" 2>/dev/null
    return $rc
  }
fi

# BSD stat wants -f %m, GNU stat wants -c %Y. Chaining them with || is not
# enough: GNU's -f is filesystem mode, which still prints for an existing file
# and would pollute the captured value with a multi-line block. Probe the GNU
# form silently first, then run whichever form this system supports.
file_mtime() {
  if stat -c %Y "$1" >/dev/null 2>&1; then
    stat -c %Y "$1"
  else
    stat -f %m "$1"
  fi
}

# Nomad names each allocation's container <task>-<alloc id>, so this finds that
# allocation's console container and nothing else on the host.
container_lookup() {
  printf '$(sudo docker ps -qf "name=%s-%s" -f "status=running" | head -n1)' "$PROD_CONSOLE_TASK" "$1"
}

# Cheap docker exec in a candidate's container, through the bastion — the same operation the
# real query uses. Leaves how busy it is in $probe_load. The caller classifies failures from $3.
probe_instance() {
  local candidate="$1" timeout_s="$2" err="${3:-/dev/null}" connect_timeout="${4:-10}" out load jobs
  # Each one-shot query keeps a timeout process alive, even while Rails waits on MySQL.
  out=$(LC_PAPER="${candidate%%/*}" probe_timeout "$timeout_s" ssh -o SendEnv=LC_PAPER -o StrictHostKeyChecking=accept-new "${SSH_MUX_OPTS[@]}" \
    -o ConnectTimeout="$connect_timeout" "admin@$PROD_BASTION" \
    "sudo docker exec $(container_lookup "${candidate#*/}") sh -c 'find /tmp/gumclaw-runner/in /tmp/gumclaw-runner/out -mmin -7 -name \"*.rb\" -o -mmin -7 -name \"*.taken\" 2>/dev/null; grep -lx timeout /proc/[0-9]*/comm 2>/dev/null; cat /proc/loadavg'" \
    </dev/null 2>"$err") || return
  # The bastion's forced command exits 0 even when its own hop was refused, so require a reading.
  load="${out##*$'\n'}"
  load="${load%%.*}"
  [[ "$load" =~ ^[0-9]+$ ]] || return 1
  jobs=$(grep -c '^/' <<<"$out" || true)
  probe_load=$(( load + 2 * jobs ))
}

# Select a console that just answered a probe if it is idle; otherwise remember the least busy.
busy_candidate=""
busy_load=""
take_if_idle() {
  if [ "$probe_load" -lt "$PROD_MAX_LOAD" ]; then
    selected="$1"
    return 0
  fi
  >&2 echo "Console on ${1%%/*} is busy, trying next..."
  if [ -z "$busy_candidate" ] || [ "$probe_load" -lt "$busy_load" ]; then
    busy_candidate="$1"
    busy_load="$probe_load"
  fi
  return 1
}

take_least_busy() {
  [ -n "$busy_candidate" ] || return 1
  selected="$busy_candidate"
  >&2 echo "No idle console; using the least busy one, on ${selected%%/*}."
}

# Candidates ("ip/alloc-id") are interpolated into remote shell commands, so only accept an IPv4
# address and a Nomad allocation UUID.
is_candidate() {
  [[ "$1" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}/[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$ ]]
}

# PROD_INSTANCE_IP narrows the choice to the console on that host; it never adds a host.
matches_pin() {
  [ -z "${PROD_INSTANCE_IP:-}" ] || [ "${1%%/*}" = "$PROD_INSTANCE_IP" ]
}

nomad_get() {
  local sock="$1" path="$2"
  curl -sfk --max-time 10 --unix-socket "$sock" "https://nomad$path"
}

# Running allocations of the console job as "ip/alloc-id" lines, shuffled so concurrent callers
# spread across hosts. The Nomad API is only reachable inside the VPC, so it rides a short-lived
# forward through the bastion; TLS is not verified, matching the deploy scripts' Nomad client.
# Call it in $(...): the EXIT trap must belong to that subshell, not to this script.
discover_console_allocations() {
  local dir sock pid allocs node_id alloc_id ip found=""
  dir=$(mktemp -d /tmp/gumroad-nomad.XXXXXX) || return 1
  sock="$dir/nomad.sock"
  ssh -o ExitOnForwardFailure=yes -o ControlMaster=no -o ControlPath=none -o ConnectTimeout=10 \
    -o StrictHostKeyChecking=accept-new -N -L "$sock:$PROD_NOMAD_ADDR" "admin@$PROD_BASTION" \
    </dev/null >/dev/null 2>"$dir/ssh.err" &
  pid=$!
  # The forward ignores SIGINT (started in the background), so it is ours to stop on every exit.
  # Expanded now on purpose: these locals are gone when the subshell's EXIT trap runs.
  # shellcheck disable=SC2064
  trap "kill $pid 2>/dev/null; rm -rf '$dir'" EXIT
  trap 'exit 1' INT TERM HUP
  for _ in $(seq 75); do
    [ -S "$sock" ] && break
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.2
  done
  if [ ! -S "$sock" ]; then
    >&2 echo "Error: could not forward the Nomad API ($PROD_NOMAD_ADDR) through $PROD_BASTION."
    cat "$dir/ssh.err" >&2
    return 1
  fi
  if ! allocs=$(nomad_get "$sock" "/v1/job/$PROD_CONSOLE_JOB/allocations" | python3 -c '
import json, random, sys
allocs = [a for a in json.load(sys.stdin) if a["ClientStatus"] == "running" and a["DesiredStatus"] == "run"]
random.shuffle(allocs)
for a in allocs:
    print(a["NodeID"], a["ID"])
' 2>/dev/null); then
    >&2 echo "Error: could not list $PROD_CONSOLE_JOB allocations from the Nomad API ($PROD_NOMAD_ADDR). Is the job registered?"
    cat "$dir/ssh.err" >&2
    return 1
  fi
  while read -r node_id alloc_id; do
    [ -n "$alloc_id" ] || continue
    if ip=$(nomad_get "$sock" "/v1/node/$node_id" \
         | python3 -c 'import json, sys; print(json.load(sys.stdin)["Attributes"]["unique.network.ip-address"])' 2>/dev/null) \
       && is_candidate "$ip/$alloc_id"; then
      found="$found$ip/$alloc_id"$'\n'
    else
      >&2 echo "Skipping allocation $alloc_id: could not read its host address from Nomad."
    fi
  done <<<"$allocs"
  # Clean up before printing: a caller that has gone away kills this subshell with SIGPIPE,
  # which skips the EXIT trap.
  kill "$pid" 2>/dev/null
  wait "$pid" 2>/dev/null
  rm -rf "$dir"
  trap - EXIT
  printf '%s' "$found"
}

# A changed-key complaint naming this address means the bastion's recorded key for it is wrong;
# requiring the address keeps an earlier hop's banner from condemning this candidate.
probe_saw_stale_key() {
  grep -qE "REMOTE HOST IDENTIFICATION HAS CHANGED|Host key verification failed" "$2" \
    && grep -qF "$1" "$2"
}

# Print the one-hop recovery command for stale bastion known_hosts entries. It has to run ON the
# bastion: LC_PAPER is what the forced command jumps to, so an instance address runs the command
# over there, where ssh-keygen exits 0 against a file that does not exist.
report_stale_key_recovery() {
  local ips="$1" keygen_cmd="" stale_ip
  for stale_ip in $ips; do
    keygen_cmd="$keygen_cmd ssh-keygen -f ~/.ssh/known_hosts -R '$stale_ip';"
  done
  >&2 echo "  clear with: LC_PAPER=127.0.0.1 ssh -o SendEnv=LC_PAPER admin@$PROD_BASTION \"$keygen_cmd\""
}

# Skip Nomad discovery while the cached list is fresh. Start from a random console each time:
# remembering one last-good console sends every caller to it.
try_cached_instance() {
  [ -f "$PROD_IP_CACHE" ] || return 1
  local age candidate remaining cache_deadline left
  local cached_candidates=()
  age=$(( $(date +%s) - $(file_mtime "$PROD_IP_CACHE") ))
  [ "$age" -ge "$PROD_IP_CACHE_TTL" ] && return 1
  # A deploy can invalidate the entire list. Reserve time to discover and probe fresh allocations.
  cache_deadline=$(( select_deadline - PROD_SELECT_BUDGET * 2 / 3 ))
  for candidate in $(sort -R "$PROD_IP_CACHE"); do
    is_candidate "$candidate" && matches_pin "$candidate" || continue
    cached_candidates+=("$candidate")
  done
  # A few hung hosts must not use the whole budget before we try a healthy peer.
  left=${#cached_candidates[@]}
  for candidate in "${cached_candidates[@]}"; do
    remaining=$(( cache_deadline - $(date +%s) ))
    [ "$remaining" -gt 0 ] || break
    remaining=$(( remaining / left ))
    left=$(( left - 1 ))
    [ "$remaining" -gt 0 ] || remaining=1
    [ "$remaining" -le 8 ] || remaining=8
    if probe_instance "$candidate" "$remaining" /dev/null 5 && take_if_idle "$candidate"; then
      >&2 echo "Using cached allocation ${selected#*/} on ${selected%%/*} (${age}s old)"
      return 0
    fi
  done
  take_least_busy
}

# A cache failure must not change the result of a query.
write_instance_cache() {
  { mkdir -p "$(dirname "$PROD_IP_CACHE")" && printf '%s\n' "$1" > "$PROD_IP_CACHE"; } \
    || >&2 echo "Warning: could not write $PROD_IP_CACHE (continuing)."
}

# A console can answer probes even when Rails cannot boot. Keep the discovery time so
# failures never extend the lifetime of the remaining entries.
forget_failed_console() {
  local tmp
  [ -f "$PROD_IP_CACHE" ] || return 0
  tmp=$(mktemp "$PROD_IP_CACHE.XXXXXX") || return 0
  if awk -v failed="$selected" '$0 != failed' "$PROD_IP_CACHE" > "$tmp" &&
     touch -r "$PROD_IP_CACHE" "$tmp" && mv "$tmp" "$PROD_IP_CACHE"; then
    return 0
  fi
  rm -f "$tmp" || true
}

# Read Ruby code from argument (string or file) or stdin.
if [ -n "$1" ]; then
  if [ -f "$1" ]; then
    ruby_code=$(cat "$1")
  else
    ruby_code="$1"
  fi
elif [ ! -t 0 ]; then
  ruby_code=$(cat)
else
  echo "Usage: $0 'Ruby code'" >&2
  echo "       $0 path/to/script.rb" >&2
  echo "       echo 'Ruby code' | $0" >&2
  exit 1
fi

if [ -n "${PROD_INSTANCE_IP:-}" ]; then
  >&2 echo "Using PROD_INSTANCE_IP override: $PROD_INSTANCE_IP"
fi
# Callers get a couple of minutes of wall clock for the WHOLE run, so every step of picking a
# console shares one deadline: a slow pool must not time the caller out before the query starts.
: "${PROD_SELECT_BUDGET:=90}"
select_deadline=$(( $(date +%s) + PROD_SELECT_BUDGET ))
selected=""
need_discovery=1
if try_cached_instance; then
  need_discovery=
fi

if [ -n "$need_discovery" ]; then
  for tool in curl python3; do
    if ! command -v "$tool" >/dev/null 2>&1; then
      echo "Error: $tool is required to find console allocations through Nomad." >&2
      exit 1
    fi
  done

  discovered=$(discover_console_allocations) || exit 1
  if [ -z "$discovered" ]; then
    echo "Error: No running $PROD_CONSOLE_JOB allocation. Every production deploy submits it (gumroad-private's deployment/nomad/production/console.nomad.erb); check \`nomad job status $PROD_CONSOLE_JOB\`. There is no fallback to a shopper host." >&2
    exit 1
  fi
  write_instance_cache "$discovered"
  candidates=""
  for candidate in $discovered; do
    matches_pin "$candidate" && candidates="$candidates $candidate"
  done
  if [ -z "$candidates" ]; then
    echo "Error: No $PROD_CONSOLE_JOB allocation runs on PROD_INSTANCE_IP=$PROD_INSTANCE_IP. Consoles run on:$(for c in $discovered; do printf ' %s' "${c%%/*}"; done)" >&2
    exit 1
  fi

  # Probe each candidate with a cheap 20s check and take the first idle one. The probe is a
  # docker exec in the console container, because that step is where a hung host stalls
  # even when SSH connects fine.
  # Hold back a third of the budget for the patient pass: five 20s timeouts would
  # otherwise drain all of it in the fast pass and the retry below would never run —
  # exactly the many-slow-hosts case it exists for.
  patient_reserve=$(( PROD_SELECT_BUDGET / 3 ))
  [ "$patient_reserve" -gt 60 ] && patient_reserve=60 || true
  fast_deadline=$(( select_deadline - patient_reserve ))

  stale_key_ips=""
  unexplained_ips=""
  slow_candidates=""
  budget_exhausted=""
  probe_err=$(mktemp)
  for candidate in $candidates; do
    ip="${candidate%%/*}"
    remaining=$(( fast_deadline - $(date +%s) ))
    if [ "$remaining" -le 5 ]; then
      budget_exhausted=1
      break
    fi
    [ "$remaining" -gt 20 ] && remaining=20 || true
    if probe_instance "$candidate" "$remaining" "$probe_err"; then
      # The onward hop can warn about a changed key and still connect, so a healthy probe is not
      # evidence that the bastion's record is right.
      if probe_saw_stale_key "$ip" "$probe_err"; then
        stale_key_ips="$stale_key_ips $ip"
      fi
      take_if_idle "$candidate" && break
      continue
    fi
    # Only treat the key as stale when SSH itself says so AND names the address we probed: other
    # probe failures (container starting, hung host, timeout) leave a CORRECT key in place, and
    # deleting it would throw away real protection against an impersonated address.
    if probe_saw_stale_key "$ip" "$probe_err"; then
      stale_key_ips="$stale_key_ips $ip"
      # Recycled addresses make a warn-and-proceed banner the steady state, so only an outright
      # refusal means the key caused the failure; anything else still deserves the patient retry.
      if grep -qF "Host key verification failed" "$probe_err"; then
        >&2 echo "Instance $ip refused: bastion holds an outdated host key, trying next..."
      else
        slow_candidates="$slow_candidates $candidate"
        >&2 echo "Instance $ip failed health probe (outdated host key noted), trying next..."
      fi
    else
      # Impatience, not a key problem: a merely slow host is still a usable hop, and clearing a
      # key would not change this candidate's failure.
      unexplained_ips="$unexplained_ips $ip"
      slow_candidates="$slow_candidates $candidate"
      >&2 echo "Instance $ip failed health probe, trying next..."
    fi
  done
  rm -f "$probe_err"
  # A responsive console avoids another 60s wait for a host that may be down.
  [ -n "$selected" ] || take_least_busy || true

  # Before giving up entirely, retry the non-stale-key failures with a patient probe.
  # The 20s pass above is deliberately impatient so one hung host cannot eat the caller's
  # whole budget, but that same impatience rejects hosts that are only slow to answer.
  # When the fast pass finds NOTHING, "every instance is unhealthy" is the less likely
  # explanation — a fleet-wide outage is rare, a fleet under load is not. On 2026-07-29
  # this aborted with all 8 candidates rejected while 10.1.34.180 answered a real query
  # fine on the very next attempt, which silently blocked every prod-console verification
  # (and every watcher built on one) until it was forced by hand with PROD_INSTANCE_IP.
  #
  # This runs only on the all-rejected path, so the common case pays nothing for it — and it
  # only gets whatever is left of the shared selection budget, so a large pool cannot turn the
  # retry into a longer stall than the failure it replaces.
  if [ -z "$selected" ] && [ -n "${slow_candidates// /}" ]; then
    if [ $(( select_deadline - $(date +%s) )) -le 5 ]; then
      # No time left for even one patient probe — don't announce a retry that won't happen.
      budget_exhausted=1
    else
      >&2 echo "No candidate answered within 20s; retrying${slow_candidates} with a patient probe..."
      for candidate in $slow_candidates; do
        ip="${candidate%%/*}"
        remaining=$(( select_deadline - $(date +%s) ))
        if [ "$remaining" -le 5 ]; then
          budget_exhausted=1
          break
        fi
        [ "$remaining" -gt 60 ] && remaining=60 || true
        connect_timeout=$(( remaining / 3 ))
        [ "$connect_timeout" -lt 5 ] && connect_timeout=5 || true
        if probe_instance "$candidate" "$remaining" /dev/null "$connect_timeout"; then
          >&2 echo "Instance $ip answered on the patient retry (slow, not unhealthy)."
          take_if_idle "$candidate" && break
        fi
      done
      [ -n "$selected" ] || take_least_busy || true
    fi
  fi

  # A stale entry means the bastion's record for that address is wrong; it is an alarm, not proof of
  # a recycle, and re-learning would trust whatever answered. The pin is not ours to drop without
  # independent key provenance, so report it and let an operator clear it.
  if [ -n "$selected" ] && [ -n "${stale_key_ips// /}" ]; then
    >&2 echo "WARNING: the bastion's host key is outdated for:$stale_key_ips (the hop continues past the mismatch, so this run is fine)."
    report_stale_key_recovery "$stale_key_ips"
  fi

  if [ -z "$selected" ]; then
    # Report what each bucket actually was. A stale key is one reason a candidate fails; saying
    # "every candidate refused because of it" would point at a cause that cannot fix the others.
    >&2 echo "Error: No $PROD_CONSOLE_JOB allocation passed the health probe."
    if [ -n "${stale_key_ips// /}" ]; then
      >&2 echo "       The bastion's host key is outdated for:$stale_key_ips"
      report_stale_key_recovery "$stale_key_ips"
    fi
    if [ -n "${unexplained_ips// /}" ]; then
      >&2 echo "       No key complaint from:$unexplained_ips — clearing keys will not fix those."
    fi
    if [ -n "$budget_exhausted" ]; then
      >&2 echo "       Ran out of the ${PROD_SELECT_BUDGET}s instance-selection budget before any candidate answered."
    fi
    >&2 echo "       Not necessarily an outage — the consoles may just be slow. Set PROD_INSTANCE_IP to pin one console's host, or raise PROD_SELECT_BUDGET."
    exit 1
  fi
fi

instance_ip="${selected%%/*}"
alloc_id="${selected#*/}"
>&2 echo "Connecting to $PROD_CONSOLE_JOB allocation $alloc_id on $instance_ip via $PROD_BASTION..."

# The guard rides inside the query itself so both the runner loop and the
# one-shot path get it, and a stale loop.rb on the host cannot skip it.
script_dir=$(cd "$(dirname "$0")" && pwd)
redis_guard="$script_dir/redis_command_guard.rb"
if [ ! -f "$redis_guard" ]; then
  echo "Error: $redis_guard is missing; refusing to run without the Redis command guard." >&2
  exit 1
fi
# exit! skips Ruby cleanup, which a stuck query would block. MySQL needs its own limit because
# a SELECT keeps running after its client is gone.
query_limits="Thread.new do
  sleep $PROD_QUERY_TIMEOUT
  \$stdout.flush
  warn 'Query stopped after ${PROD_QUERY_TIMEOUT}s. Narrow it, or raise PROD_QUERY_TIMEOUT.'
  exit!(124)
end
# MySQL uses zero for an unlimited session. Keep any stricter limit on each connection.
ActiveRecord::Base.connection.execute('SET SESSION max_execution_time =
  CAST(LEAST(COALESCE(NULLIF(@@session.max_execution_time, 0), ${PROD_QUERY_TIMEOUT}000), ${PROD_QUERY_TIMEOUT}000) AS UNSIGNED)
')"
ruby_code="$(grep -v '^# frozen_string_literal' "$redis_guard")
$query_limits
$ruby_code"
encoded=$(printf '%s\n' "$ruby_code" | base64 | tr -d '\n')

# Warm path: a persistent `rails runner` loop on the host serves spooled
# queries so only the FIRST call after a host recycle pays Rails boot.
# Replica-only: a non-default DB host var (i.e. a primary write session) must
# never ride a loop that was booted pointing at the replica, so it always
# takes the one-shot path below. PROD_NO_RUNNER_LOOP=1 opts out entirely.
runner_loop_ok=1
[ -n "${PROD_NO_RUNNER_LOOP:-}" ] && runner_loop_ok=
[ "$PROD_DB_HOST_VAR" != "DATABASE_WORKER_REPLICA1_HOST" ] && runner_loop_ok=
[ -f "$script_dir/prod_runner_loop.rb" ] || runner_loop_ok=
[ "$PROD_QUERY_TIMEOUT" -gt "$RUNNER_LOOP_MAX_TIMEOUT" ] && runner_loop_ok=

if [ -n "$runner_loop_ok" ]; then
  loop_b64=$(base64 < "$script_dir/prod_runner_loop.rb" | tr -d '\n')
  # Runs INSIDE the console container. Quoted heredoc, placeholders substituted
  # below — remote $vars here must not expand on this machine.
  remote_script=$(cat <<'REMOTE'
set -u
BASE=/tmp/gumclaw-runner

# The loop evals whatever lands in in/ with THIS shell's privileges, and /tmp
# is world-writable inside the container. Refuse a spool tree someone else
# pre-created (symlink or foreign owner) — otherwise a lower-privileged
# process could plant loop.rb or job files for a higher-privileged loop.
# The -L re-check after mkdir catches a symlink swapped in between the two.
mkdir -p "$BASE"
if [ -L "$BASE" ] || [ ! -d "$BASE" ] || [ "$(stat -c %u "$BASE")" != "$(id -u)" ]; then
  echo "GUMCLAW_LOOP_FALLBACK_OK: spool dir $BASE is a symlink or owned by someone else" >&2
  exit 97
fi
chmod 700 "$BASE"
mkdir -p "$BASE/in" "$BASE/out"

# flock is required for the single-booter lock below; without it the loop
# path cannot boot safely, and the one-shot path costs only the Rails boot.
if ! command -v flock >/dev/null 2>&1; then
  echo "GUMCLAW_LOOP_FALLBACK_OK: flock unavailable in container" >&2
  exit 97
fi

job_id=$(date +%s)-$$-$RANDOM
new_sum=$(echo "__LOOP_B64__" | base64 --decode | md5sum | awk '{print $1}')

# PID-reuse guard: loop.pid can outlive its process (SIGKILL, crash), and a
# recycled PID can belong to anything — this shell can run as root, so a
# blind kill could hit a puma worker. Only treat a PID as ours when its
# cmdline still names our loop script.
pid_is_loop() {
  [ -n "$1" ] && grep -qaF "$BASE/loop.rb" "/proc/$1/cmdline" 2>/dev/null
}
loop_pid_alive() {
  local pid
  pid=$(cat "$BASE/loop.pid" 2>/dev/null) || return 1
  pid_is_loop "$pid"
}

loop_alive=
live_pid=$(cat "$BASE/loop.pid" 2>/dev/null || echo "")
if pid_is_loop "$live_pid"; then
  loop_alive=1
  # A live loop running stale code stays stale until the host recycles —
  # replace it so client and loop can never disagree on the job contract.
  old_sum=$(md5sum "$BASE/loop.rb" 2>/dev/null | awk '{print $1}')
  if [ "$old_sum" != "$new_sum" ]; then
    # Only the loop parent publishes results, so killing it mid-job strands
    # that caller at rc 96. A recent .taken with no rc yet means a job may be
    # executing: serve THIS query one-shot and let a later idle call do the
    # replacement. (A job taken between this check and the kill below
    # degrades to the existing accepted rc-96 path, nothing worse.)
    if [ -n "$(find "$BASE/out" -name '*.taken' -mmin -7 2>/dev/null | head -n1)" ]; then
      echo "GUMCLAW_LOOP_FALLBACK_OK: stale loop is busy; deferring replacement" >&2
      exit 97
    fi
    # Signal only the PID we validated above, and wait for it to exit before
    # spooling: a still-running old loop uses the OLD job contract and could
    # claim the job this run is about to spool.
    kill "$live_pid" 2>/dev/null
    tries=0
    while pid_is_loop "$live_pid" && [ "$tries" -lt 50 ]; do
      sleep 0.2
      tries=$(( tries + 1 ))
    done
    if pid_is_loop "$live_pid"; then
      echo "GUMCLAW_LOOP_FALLBACK_OK: stale loop did not exit; deferring replacement" >&2
      exit 97
    fi
    rm -f "$BASE/loop.pid" "$BASE/starting"
    loop_alive=
  fi
fi
if [ -z "$loop_alive" ]; then
  # One booter at a time: concurrent cold callers would each boot a loop and
  # all but one exit after wasting a full Rails boot. flock serializes the
  # whole decide-and-boot step and cannot go stale (the kernel releases it
  # when the holder exits), so the age check on `starting` — which outlives a
  # successful boot on purpose, for the client's dead-loop grace below — runs
  # with no takeover race. Boot rc 2 = the loop script could not be written.
  (
    flock -n 9 || exit 0
    now=$(date +%s)
    if [ -f "$BASE/starting" ] && [ $(( now - $(cat "$BASE/starting" 2>/dev/null || echo 0) )) -lt 180 ]; then
      exit 0
    fi
    echo "$now" > "$BASE/starting"
    # Lock holder writes loop.rb — losers must not overwrite it mid-boot with
    # their own version. A failed write (e.g. ENOSPC) would boot a truncated
    # script: release the claim and tell the client a one-shot re-run is safe.
    if ! echo "__LOOP_B64__" | base64 --decode > "$BASE/loop.rb"; then
      rm -f "$BASE/loop.rb" "$BASE/starting"
      exit 2
    fi
    # No cd: bundle needs the app's Gemfile, i.e. the container WORKDIR the
    # one-shot path already relies on.
    ( DATABASE_HOST="$__DB_HOST_VAR__" nohup bundle exec rails runner "$BASE/loop.rb" > "$BASE/loop.log" 2>&1 & )
  ) 9>"$BASE/boot.lock"
  if [ "$?" -eq 2 ]; then
    echo "GUMCLAW_LOOP_FALLBACK_OK: could not write the loop script" >&2
    exit 97
  fi
fi
# A partial spool write (e.g. ENOSPC) must never be published — the loop
# would eval truncated Ruby as if it were the query. The job is provably
# unclaimed here, so a one-shot re-run is safe.
if ! echo "__QUERY_B64__" | base64 --decode > "$BASE/in/$job_id.rb.tmp"; then
  rm -f "$BASE/in/$job_id.rb.tmp"
  echo "GUMCLAW_LOOP_FALLBACK_OK: could not spool the job" >&2
  exit 97
fi
mv "$BASE/in/$job_id.rb.tmp" "$BASE/in/$job_id.rb"
# Two-phase deadline keyed on the loop's .taken marker. QUEUE time (loop boot
# ~15s + earlier jobs, each capped at 300s) must not eat the EXECUTION budget,
# or a query behind a slow neighbour gets re-run one-shot while still running.
spool_time=$(date +%s)
queue_deadline=$(( spool_time + 420 ))
exec_deadline=
while [ ! -f "$BASE/out/$job_id.rc" ]; do
  now=$(date +%s)
  if [ -z "$exec_deadline" ] && [ -f "$BASE/out/$job_id.taken" ]; then
    exec_deadline=$(( now + 360 ))
  fi
  if [ -n "$exec_deadline" ]; then
    if [ "$now" -ge "$exec_deadline" ]; then
      # Taken but no result: the query may still be executing. Never re-run.
      echo "gumclaw runner loop took the query but produced no result; NOT re-running. See $BASE/loop.log on the host" >&2
      rm -f "$BASE/out/$job_id.taken"
      exit 96
    fi
  else
    dead_loop=
    # The 10s grace covers the flock winner's window between taking the boot
    # lock and writing `starting`: a missing file reads as age-infinite and
    # would otherwise trip this check on the very first poll.
    if ! loop_pid_alive \
       && [ $(( now - spool_time )) -ge 10 ] \
       && [ $(( now - $(cat "$BASE/starting" 2>/dev/null || echo 0) )) -ge 180 ]; then
      dead_loop=1
    fi
    if [ "$now" -ge "$queue_deadline" ] || [ -n "$dead_loop" ]; then
      # Job still spooled, never picked up — remove it and tell the client a
      # one-shot re-run is safe. The sentinel goes on stderr because exit
      # codes cannot be trusted here: the query's own rc passes through this
      # script verbatim, so ANY reserved number could collide with it.
      rm -f "$BASE/in/$job_id.rb"
      echo "GUMCLAW_LOOP_FALLBACK_OK: query was never picked up" >&2
      exit 97
    fi
  fi
  sleep 0.2
done
cat "$BASE/out/$job_id.out" 2>/dev/null
cat "$BASE/out/$job_id.err" >&2 2>/dev/null
rc=$(cat "$BASE/out/$job_id.rc")
rm -f "$BASE/out/$job_id.out" "$BASE/out/$job_id.err" "$BASE/out/$job_id.rc" "$BASE/out/$job_id.taken"
exit "$rc"
REMOTE
)
  remote_script=${remote_script//__LOOP_B64__/$loop_b64}
  remote_script=${remote_script//__QUERY_B64__/$encoded}
  remote_script=${remote_script//__DB_HOST_VAR__/$PROD_DB_HOST_VAR}
  remote_b64=$(printf '%s\n' "$remote_script" | base64 | tr -d '\n')

  loop_err=$(mktemp)
  set +e
  LC_PAPER="$instance_ip" ssh -o SendEnv=LC_PAPER -o StrictHostKeyChecking=accept-new "${SSH_MUX_OPTS[@]}" "admin@$PROD_BASTION" \
    "sudo docker exec -i $(container_lookup "$alloc_id") bash -c \"echo '$remote_b64' | base64 --decode | bash\"" \
    2>"$loop_err"
  loop_rc=$?
  set -e
  cat "$loop_err" >&2
  fallback_ok=
  grep -q "GUMCLAW_LOOP_FALLBACK_OK" "$loop_err" && fallback_ok=1
  rm -f "$loop_err"
  if [ "$loop_rc" -eq 0 ]; then
    exit 0
  fi
  if [ -z "$fallback_ok" ]; then
    # Anything else — the query ran and failed, or it may still be executing
    # (rc 96), or the transport dropped mid-flight (rc 255, spool state
    # unknown). Do not re-run: even read-only code should not silently
    # execute twice.
    forget_failed_console
    exit "$loop_rc"
  fi
  >&2 echo "Runner loop never took the query; falling back to one-shot rails runner."
fi

# The query stops itself at its limit; this outer one also covers a stuck Rails boot.
LC_PAPER="$instance_ip" ssh -o SendEnv=LC_PAPER -o StrictHostKeyChecking=accept-new "${SSH_MUX_OPTS[@]}" "admin@$PROD_BASTION" \
  "sudo docker exec -i $(container_lookup "$alloc_id") bash -c \"echo '$encoded' | base64 --decode | DATABASE_HOST=\\\$$PROD_DB_HOST_VAR timeout -k 10 $(( PROD_QUERY_TIMEOUT + 60 )) bundle exec rails runner -\"" || {
    rc=$?
    forget_failed_console
    exit "$rc"
  }
