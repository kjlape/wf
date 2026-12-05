# Shared by the checks (sourced): run wf in the simulation's project, read a
# run's events with jq, wait for a condition, and fail with the evidence.
set -euo pipefail
SIM=${SIM:-$(cd "$(dirname "$0")/.." && pwd)/sim}
check=$(basename "$0" .sh)
runs=()
t0=$SECONDS

# A command in ~/proj as the user wf.
wfsh() { "$SIM" as-wf "cd ~/proj && $1"; }

say() { printf '  [%4ds] %s\n' $((SECONDS - t0)) "$*"; }

# The failing assertion, each run's wf show and the daemon's journal tail.
fail() {
  echo "FAIL $check: $*"
  for r in "${runs[@]}"; do wfsh "wf show $r" || true; done
  wfsh 'wf daemon status' || true
  "$SIM" journal 60 || true
  exit 1
}

# Starts a run in the daemon and prints its id.
start_bg() {
  local out id
  out=$(wfsh "wf run $1 --background e2e") || fail "wf run $1 --background: $out"
  id=$(sed -n 's/^wf: \(r-[0-9a-f]*\) started in the daemon.*/\1/p' <<<"$out")
  [ -n "$id" ] || fail "no run id in: $out"
  echo "$id"
}

# True when jq's filter is true of the run's events (slurped into an array).
has() { wfsh "wf events $1 | jq -se '$2' >/dev/null" 2>/dev/null; }

# The run's state line from wf status (running, paused, done, ...).
state() { wfsh "wf status $1" 2>/dev/null | sed -n 's/^state: *\([a-z_]*\).*/\1/p'; }

# Waits up to <seconds> for a command (run on the host) to succeed.
wait_for() {
  local limit=$1 what=$2; shift 2
  local until=$((SECONDS + limit))
  until "$@"; do
    [ $SECONDS -lt "$until" ] || fail "waited ${limit}s for $what"
    sleep 2
  done
  say "$what"
}

# The step lengths, in seconds, that bin/think and bin/slow sleep.
lengths() { wfsh "mkdir -p .e2e && echo $1 > .e2e/think && echo $2 > .e2e/slow"; }

# A clean start: no stop request left, the daemon running.
daemon_up() {
  wfsh 'wf daemon start' >/dev/null || fail "wf daemon start"
  wait_for 30 "daemon running" wfsh 'wf daemon status >/dev/null'
}

# Each run's first step.entered after its run.paused is the step after it.
next_step_is() {
  has "$1" "(map(select(.type == \"run.paused\")) | last | .seq) as \$p
            | map(select(.type == \"step.entered\" and .seq > \$p)) | first | .payload.to == \"$2\""
}

ended_done() { has "$1" 'any(.type == "run.ended" and .payload.cause == "done")'; }

ok() { echo "ok $check ($((SECONDS - t0))s)"; }
