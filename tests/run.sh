#!/usr/bin/env bash
# Unit tests for server-stats.sh. Runs anywhere with bash; no dependencies.
# Usage: ./tests/run.sh
set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SCRIPT=$ROOT/server-stats.sh
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

pass=0
fail=0

check() {
  local name=$1 expected=$2 actual=$3
  if [[ $expected == "$actual" ]]; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    printf 'FAIL: %s\n  expected: %s\n  actual:   %s\n' "$name" "${expected//$'\n'/\\n}" "${actual//$'\n'/\\n}"
  fi
}

# Source the script in a subshell, apply stubs, then call the function under test.
call() {
  local stubs=$1
  shift
  (
    source "$SCRIPT"
    set +e
    eval "$stubs"
    "$@"
  )
}

# human / pct
check "human 0"        "0.0 B"     "$(call '' human 0)"
check "human KiB"      "1.5 KiB"   "$(call '' human 1536)"
check "human GiB"      "5.0 GiB"   "$(call '' human 5368709120)"
check "pct"            "12.5"      "$(call '' pct 25 200)"
check "pct zero div"   "0.0"       "$(call '' pct 5 0)"

# cpu_usage: first sample 1000 total / 700 idle, second 2000 / 1400 => 30% busy.
cpu_stubs() {
  local flag=$TMP/$1 first=$2 second=$3
  echo "cpu_sample() { if [[ -e $flag ]]; then echo '$second'; else touch $flag; echo '$first'; fi; }; sleep() { :; }"
}
check "cpu 30%"    "30.0"  "$(call "$(cpu_stubs a '1000 700' '2000 1400')" cpu_usage)"
check "cpu idle"   "0.0"   "$(call "$(cpu_stubs b '1000 700' '2000 1700')" cpu_usage)"
check "cpu no delta" "0.0" "$(call "$(cpu_stubs c '1000 700' '1000 700')" cpu_usage)"

# cpu_sample: sums user..steal, idle = idle + iowait.
mkdir -p "$TMP/proc"
printf 'cpu  100 10 50 700 100 5 5 30 0 0\ncpu0 1 1 1 1 1 1 1 1 0 0\n' >"$TMP/proc/stat"
check "cpu_sample" "1000 800" "$(PROC=$TMP/proc call '' cpu_sample)"

# memory_usage: 8 GiB total, 2 GiB available.
printf 'MemTotal:        8388608 kB\nMemFree:          100000 kB\nMemAvailable:    2097152 kB\n' >"$TMP/proc/meminfo"
check "memory_usage" \
  $'Total : 8.0 GiB\nUsed  : 6.0 GiB (75.0%)\nFree  : 2.0 GiB (25.0%)' \
  "$(PROC=$TMP/proc call '' memory_usage)"

# disk_usage: duplicate device (bind mount) counted once; sizes in 1K blocks.
df_stub='df() { printf "Filesystem 1024-blocks Used Available Capacity Mounted\n/dev/sda1 1024 512 512 50%% /\n/dev/sdb1 1024 0 1024 0%% /data\n/dev/sda1 1024 512 512 50%% /bind\n"; }'
check "disk_usage" \
  $'Total : 2.0 MiB\nUsed  : 512.0 KiB (25.0%)\nFree  : 1.5 MiB (75.0%)' \
  "$(call "$df_stub" disk_usage)"

# uptime_human: 93784s = 1d 2h 3m.
echo "93784.55 1000.00" >"$TMP/proc/uptime"
check "uptime_human" "1d 2h 3m" "$(PROC=$TMP/proc call '' uptime_human)"

# Missing /proc: clean failure, not a stack of awk errors.
out=$(PROC=$TMP/nope bash "$SCRIPT" 2>&1)
code=$?
check "no proc exit code" "1" "$code"
check "no proc message"   "server-stats.sh: Linux /proc filesystem not found" "$out"

# End-to-end smoke test, real system. Linux only.
if [[ $(uname -s) == Linux ]]; then
  out=$(bash "$SCRIPT" 2>&1)
  check "smoke exit code" "0" "$?"
  for header in "== CPU ==" "== Memory ==" "== Disk ==" "== Top 5 processes by CPU ==" \
    "== Top 5 processes by memory ==" "== System =="; do
    [[ $out == *"$header"* ]] && found=yes || found=no
    check "smoke header: $header" "yes" "$found"
  done
else
  echo "skip: smoke test needs Linux"
fi

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[[ $fail -eq 0 ]]
