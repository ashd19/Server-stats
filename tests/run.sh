#!/usr/bin/env bash
# Unit tests for server-stats.sh and slow-check.sh. Runs anywhere with bash; no dependencies.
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

# ---- slow-check.sh ----
SCRIPT=$ROOT/slow-check.sh
P=$TMP/slow
mkdir -p "$P"

# cpu_usage prints "<busy %> <iowait %>". Samples are "<total> <idle> <iowait>".
slow_cpu_stubs() {
  local flag=$TMP/$1 first=$2 second=$3
  echo "cpu_sample() { if [[ -e $flag ]]; then echo '$second'; else touch $flag; echo '$first'; fi; }; sleep() { :; }"
}
check "slow cpu 30% busy, 20% iowait" "30.0 20.0" "$(call "$(slow_cpu_stubs d '1000 700 100' '2000 1400 300')" cpu_usage)"
check "slow cpu idle"                 "0.0 0.0"   "$(call "$(slow_cpu_stubs e '1000 700 100' '2000 1700 100')" cpu_usage)"
check "slow cpu no delta"             "0.0 0.0"   "$(call "$(slow_cpu_stubs f '1000 700 100' '1000 700 100')" cpu_usage)"

# cpu_sample: total = user..steal, idle = idle + iowait.
printf 'cpu  100 10 50 700 100 5 5 30 0 0\ncpu0 1 1 1 1 1 1 1 1 0 0\n' >"$P/stat"
check "slow cpu_sample" "1000 800 100" "$(PROC=$P call '' cpu_sample)"

# swap_usage: 2 GiB total, 1.5 GiB free => 512 MiB used (25%).
printf 'MemTotal: 8388608 kB\nSwapTotal: 2097152 kB\nSwapFree: 1572864 kB\n' >"$P/meminfo"
check "swap in use" "512.0 MiB of 2.0 GiB (25.0%)" "$(PROC=$P call '' swap_usage)"
printf 'MemTotal: 8388608 kB\nSwapTotal: 0 kB\nSwapFree: 0 kB\n' >"$P/meminfo"
check "swap none"   "none" "$(PROC=$P call '' swap_usage)"
printf 'MemTotal: 8388608 kB\n' >"$P/meminfo"
check "swap lines missing" "none" "$(PROC=$P call '' swap_usage)"

# load_average: flags HIGH only when 1m load exceeds core count.
printf 'processor\t: 0\nmodel name\t: x\nprocessor\t: 1\n' >"$P/cpuinfo"
echo "0.50 0.40 0.30 1/100 123" >"$P/loadavg"
check "load ok"   "0.50 0.40 0.30 (1m 5m 15m) on 2 core(s)" "$(PROC=$P call '' load_average)"
echo "3.00 0.40 0.30 1/100 123" >"$P/loadavg"
check "load high" "3.00 0.40 0.30 (1m 5m 15m) on 2 core(s) - HIGH" "$(PROC=$P call '' load_average)"

# top_cpu_processes: only the 2nd top iteration, capped at 5 rows.
{
  echo 'top - 10:00:00 up 1 day,  1 user,  load average: 0.10, 0.10, 0.10'
  echo 'Tasks: 100 total'
  echo
  echo '    PID USER      PR  NI    VIRT    RES    SHR S  %CPU  %MEM     TIME+ COMMAND'
  echo '      1 stale     20   0   10000   1000    500 S  99.0   0.1   0:01.00 stale'
  echo 'top - 10:00:01 up 1 day,  1 user,  load average: 0.10, 0.10, 0.10'
  echo 'Tasks: 100 total'
  echo
  echo '    PID USER      PR  NI    VIRT    RES    SHR S  %CPU  %MEM     TIME+ COMMAND'
  for i in 1 2 3 4 5 6; do
    echo "     $i alice     20   0   10000   1000    500 R  $((70 - i)).5   2.5   0:10.00 proc$i"
  done
} >"$TMP/top.out"
expected=$(printf '%7s %-12s %5s %5s %s\n' PID USER %CPU %MEM COMMAND
  for i in 1 2 3 4 5; do printf '%7s %-12s %5s %5s %s\n' "$i" alice "$((70 - i)).5" 2.5 "proc$i"; done)
check "top_cpu_processes" "$expected" "$(call "top() { cat $TMP/top.out; }" top_cpu_processes)"

out=$(PROC=$TMP/nope bash "$SCRIPT" 2>&1)
code=$?
check "slow no proc exit code" "1" "$code"
check "slow no proc message"   "slow-check.sh: Linux /proc filesystem not found" "$out"

if [[ $(uname -s) == Linux ]]; then
  out=$(bash "$SCRIPT" 2>&1)
  check "slow smoke exit code" "0" "$?"
  for header in "== Load ==" "== CPU (1s sample) ==" "== Swap ==" "== Top 5 processes by CPU (1s sample) =="; do
    [[ $out == *"$header"* ]] && found=yes || found=no
    check "slow smoke header: $header" "yes" "$found"
  done
fi

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[[ $fail -eq 0 ]]
