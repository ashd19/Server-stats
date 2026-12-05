# server-stats

Bash script that prints a quick performance snapshot of a Linux server.

## Stats shown

- Total CPU usage
- Memory: total / used / free with percentages
- Disk: total / used / free with percentages
- Top 5 processes by CPU
- Top 5 processes by memory
- Extras: OS version, kernel, uptime, load average, logged-in users, failed login attempts

## Requirements

Linux with `bash`, `awk`, `df`, `ps` (procps) and `who`. No other dependencies.

## Usage

1. Clone the repo:

   ```bash
   git clone <repo-url>
   cd Server-stats
   ```

2. Make the script executable:

   ```bash
   chmod +x server-stats.sh
   ```

3. Run it:

   ```bash
   ./server-stats.sh
   ```

   Run with `sudo` to include the failed login count (auth logs are root-only):

   ```bash
   sudo ./server-stats.sh
   ```

## slow-check.sh

Separate triage script for when the server feels slow, an alternative to opening `htop`. Takes live 1 second samples and shows:

- Load average vs core count (flagged `HIGH` when 1 minute load exceeds the cores)
- CPU busy % and I/O wait % (high I/O wait with low CPU means the server is stuck on disk)
- Swap in use (swapping usually means memory pressure)
- Top 5 processes by CPU right now

```bash
chmod +x slow-check.sh
./slow-check.sh
```

Needs `top` (procps) on top of the requirements above. Takes about 2 seconds. Top CPU comes from a live `top` sample, so a process spiking right now shows up, unlike the lifetime average in `server-stats.sh`.

## Tests

```bash
./tests/run.sh
```

Covers both scripts. Unit tests run on any machine with bash, using fixture data. On Linux the run also includes end-to-end smoke tests.

## Notes

- CPU usage is measured over a 1 second sample.
- "Used" memory is `MemTotal - MemAvailable`, so reclaimable cache counts as free.
- Disk totals sum all real filesystems, excluding `tmpfs`, `devtmpfs`, `squashfs` and `efivarfs`.
- Per-process CPU comes from `ps`, which reports average CPU since the process started, not an instant reading.
- Failed logins count `Failed password` entries from `/var/log/auth.log`, `/var/log/secure` or the `sshd` journal. Shows `n/a` when none are readable.
