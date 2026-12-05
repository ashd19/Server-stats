#!/usr/bin/env bash
# slow-check.sh - quick "why is this server slow?" triage for Linux.
# Live 1 second samples of load, CPU, I/O wait, swap and busiest processes.
set -euo pipefail

PROC=${PROC:-/proc}

section() { printf '\n== %s ==\n' "$1"; }

human() {
  awk -v b="$1" 'BEGIN {
    split("B KiB MiB GiB TiB PiB", u)
    i = 1
    while (b >= 1024 && i < 6) { b /= 1024; i++ }
    printf "%.1f %s", b, u[i]
  }'
}

pct() { awk -v n="$1" -v d="$2" 'BEGIN { printf "%.1f", (d > 0) ? 100 * n / d : 0 }'; }

# Prints "<total> <idle> <iowait>" jiffies for all CPUs (total = user..steal; idle includes iowait).
cpu_sample() {
  awk '/^cpu / { t = 0; for (i = 2; i <= 9; i++) t += $i; print t, $5 + $6, $6 }' "$PROC/stat"
}

# Prints "<busy %> <iowait %>" over a 1 second window.
cpu_usage() {
  local t1 i1 w1 t2 i2 w2
  read -r t1 i1 w1 < <(cpu_sample)
  sleep 1
  read -r t2 i2 w2 < <(cpu_sample)
  awk -v dt=$((t2 - t1)) -v di=$((i2 - i1)) -v dw=$((w2 - w1)) \
    'BEGIN { printf "%.1f %.1f", (dt > 0) ? 100 * (dt - di) / dt : 0, (dt > 0) ? 100 * dw / dt : 0 }'
}

swap_usage() {
  local total free used
  read -r total free < <(awk '
    /^SwapTotal:/ { t = $2 * 1024 }
    /^SwapFree:/  { f = $2 * 1024 }
    END { print t + 0, f + 0 }' "$PROC/meminfo")
  if ((total > 0)); then
    used=$((total - free))
    echo "$(human "$used") of $(human "$total") ($(pct "$used" "$total")%)"
  else
    echo "none"
  fi
}

load_average() {
  local l1 l5 l15 cores
  read -r l1 l5 l15 _ <"$PROC/loadavg"
  cores=$(grep -c '^processor' "$PROC/cpuinfo" || true)
  if ((cores > 0)); then
    awk -v a="$l1" -v b="$l5" -v c="$l15" -v n="$cores" \
      'BEGIN { printf "%s %s %s (1m 5m 15m) on %d core(s)%s", a, b, c, n, (a > n) ? " - HIGH" : "" }'
  else
    echo "$l1 $l5 $l15 (1m 5m 15m)"
  fi
}

# Uses the second top iteration: the first one reports averages since process start.
top_cpu_processes() {
  LC_ALL=C TERM=${TERM:-dumb} top -b -n 2 -d 1 | awk '
    /^top -/ { iter++ }
    iter == 2 && $1 == "PID" {
      rows = 1
      printf "%7s %-12s %5s %5s %s\n", "PID", "USER", "%CPU", "%MEM", "COMMAND"
      next
    }
    iter == 2 && rows && n < 5 && NF >= 12 {
      printf "%7s %-12s %5s %5s %s\n", $1, $2, $9, $10, $12
      n++
    }'
}

main() {
  if [[ ! -r $PROC/stat || ! -r $PROC/meminfo || ! -r $PROC/loadavg ]]; then
    echo "slow-check.sh: Linux /proc filesystem not found" >&2
    exit 1
  fi

  echo "Slow-server check for $(hostname) - $(date '+%Y-%m-%d %H:%M:%S %Z')"

  section "Load"
  echo "Load avg   : $(load_average)"

  section "CPU (1s sample)"
  local busy iowait
  read -r busy iowait < <(cpu_usage)
  echo "Busy       : ${busy}%"
  echo "I/O wait   : ${iowait}%"

  section "Swap"
  echo "In use     : $(swap_usage)"

  section "Top 5 processes by CPU (1s sample)"
  top_cpu_processes
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  main "$@"
fi
