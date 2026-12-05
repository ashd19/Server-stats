#!/usr/bin/env bash
# server-stats.sh - basic Linux server performance snapshot.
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

# Prints "<total jiffies> <idle jiffies>" for all CPUs (user..steal; idle = idle + iowait).
cpu_sample() {
  awk '/^cpu / { t = 0; for (i = 2; i <= 9; i++) t += $i; print t, $5 + $6 }' "$PROC/stat"
}

cpu_usage() {
  local t1 i1 t2 i2
  read -r t1 i1 < <(cpu_sample)
  sleep 1
  read -r t2 i2 < <(cpu_sample)
  awk -v dt=$((t2 - t1)) -v di=$((i2 - i1)) \
    'BEGIN { printf "%.1f", (dt > 0) ? 100 * (dt - di) / dt : 0 }'
}

memory_usage() {
  local total avail used
  read -r total avail < <(awk '
    /^MemTotal:/     { t = $2 * 1024 }
    /^MemAvailable:/ { a = $2 * 1024 }
    END { print t, a }' "$PROC/meminfo")
  used=$((total - avail))
  echo "Total : $(human "$total")"
  echo "Used  : $(human "$used") ($(pct "$used" "$total")%)"
  echo "Free  : $(human "$avail") ($(pct "$avail" "$total")%)"
}

# Sums real filesystems; dedupe by device so bind mounts are not counted twice.
disk_usage() {
  local used free
  read -r used free < <(df -P -k -x tmpfs -x devtmpfs -x squashfs -x efivarfs |
    awk 'NR > 1 && !seen[$1]++ { u += $3; f += $4 } END { print u * 1024, f * 1024 }')
  local total=$((used + free))
  echo "Total : $(human "$total")"
  echo "Used  : $(human "$used") ($(pct "$used" "$total")%)"
  echo "Free  : $(human "$free") ($(pct "$free" "$total")%)"
}

top_processes() {
  ps -eo pid,user:12,pcpu,pmem,comm --sort="-$1" | awk 'NR <= 6'
}

os_version() {
  if [[ -r /etc/os-release ]]; then
    # shellcheck disable=SC1091
    (. /etc/os-release && echo "${PRETTY_NAME:-$NAME}")
  else
    uname -s
  fi
}

uptime_human() {
  awk '{ s = int($1); printf "%dd %dh %dm", s / 86400, (s % 86400) / 3600, (s % 3600) / 60 }' "$PROC/uptime"
}

logged_in_users() {
  local list
  list=$(who)
  if [[ -z $list ]]; then
    echo "none"
  else
    echo "$(wc -l <<<"$list" | tr -d ' ') session(s)"
    awk '{ printf "  %s on %s since %s %s\n", $1, $2, $3, $4 }' <<<"$list"
  fi
}

# Auth logs usually need root; report n/a instead of failing.
failed_logins() {
  if [[ -r /var/log/auth.log ]]; then
    grep -c "Failed password" /var/log/auth.log || true
  elif [[ -r /var/log/secure ]]; then
    grep -c "Failed password" /var/log/secure || true
  elif command -v journalctl >/dev/null 2>&1 && journalctl -q -t sshd --no-pager -n 1 >/dev/null 2>&1; then
    journalctl -q -t sshd --no-pager | grep -c "Failed password" || true
  else
    echo "n/a (run as root or with sudo)"
  fi
}

main() {
  if [[ ! -r $PROC/stat || ! -r $PROC/meminfo ]]; then
    echo "server-stats.sh: Linux /proc filesystem not found" >&2
    exit 1
  fi

  echo "Server stats for $(hostname) - $(date '+%Y-%m-%d %H:%M:%S %Z')"

  section "CPU"
  echo "Total usage: $(cpu_usage)%"

  section "Memory"
  memory_usage

  section "Disk"
  disk_usage

  section "Top 5 processes by CPU"
  top_processes pcpu

  section "Top 5 processes by memory"
  top_processes pmem

  section "System"
  echo "OS         : $(os_version)"
  echo "Kernel     : $(uname -r)"
  echo "Uptime     : $(uptime_human)"
  echo "Load avg   : $(cut -d' ' -f1-3 "$PROC/loadavg") (1m 5m 15m)"
  echo "Users      : $(logged_in_users)"
  echo "Failed logins: $(failed_logins)"
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  main "$@"
fi
