#!/usr/bin/env bash
set -euo pipefail

# Lightweight background runner telemetry sampler for GitHub Actions.
# Usage:
#   ./scripts/ci-telemetry.sh start <metrics_dir> [interval_sec]
#   ./scripts/ci-telemetry.sh stop  <metrics_dir>

CMD="${1:-}"
METRICS_DIR="${2:-ci-metrics}"
INTERVAL="${3:-15}"
PID_FILE="$METRICS_DIR/telemetry.pid"
CSV_FILE="$METRICS_DIR/telemetry.csv"
ERR_FILE="$METRICS_DIR/telemetry.err"

case "$CMD" in
  start)
    mkdir -p "$METRICS_DIR"
    if [[ -f "$PID_FILE" ]] && kill -0 "$(cat "$PID_FILE")" 2>/dev/null; then
      echo "Telemetry sampler already running (PID $(cat "$PID_FILE"))"
      exit 0
    fi

    echo "timestamp,elapsed_sec,cpu_pct,ram_used_gb,ram_total_gb,disk_free_gb,load_1m" > "$CSV_FILE"
    nohup python3 -u - "$INTERVAL" "$CSV_FILE" </dev/null >/dev/null 2>"$ERR_FILE" << 'PY_LOOP' &
import os, sys, time

interval = max(1.0, float(sys.argv[1]))
csv_path = sys.argv[2]

def read_cpu():
    with open("/proc/stat") as f:
        parts = [int(x) for x in f.readline().split()[1:9]]
    idle = parts[3] + parts[4]
    total = sum(parts)
    return idle, total

def sample(prev_idle, prev_total, start_t):
    idle, total = read_cpu()
    d_idle = idle - prev_idle
    d_tot = total - prev_total
    cpu_pct = ((1.0 - (d_idle / d_tot)) * 100.0) if d_tot > 0 else 0.0

    mem = {}
    with open("/proc/meminfo") as f:
        for line in f:
            k, v = line.split(":", 1)
            mem[k] = int(v.strip().split()[0])
    ram_total_gb = mem.get("MemTotal", 0) / 1048576.0
    ram_avail_gb = mem.get("MemAvailable", mem.get("MemFree", 0)) / 1048576.0
    ram_used_gb = max(0.0, ram_total_gb - ram_avail_gb)

    st = os.statvfs("/")
    disk_free_gb = (st.f_bavail * st.f_frsize) / (1024.0 ** 3)

    with open("/proc/loadavg") as f:
        load_1m = float(f.readline().split()[0])

    elapsed = int(time.monotonic() - start_t)
    ts = time.strftime("%H:%M:%S", time.gmtime())
    line = f"{ts},{elapsed},{cpu_pct:.1f},{ram_used_gb:.2f},{ram_total_gb:.2f},{disk_free_gb:.2f},{load_1m:.2f}\n"
    with open(csv_path, "a") as out:
        out.write(line)
        out.flush()
    return idle, total

start_t = time.monotonic()
prev_idle, prev_total = read_cpu()
while True:
    time.sleep(interval)
    prev_idle, prev_total = sample(prev_idle, prev_total, start_t)
PY_LOOP

    echo "$!" > "$PID_FILE"
    echo "Started telemetry sampler (PID $!, interval=${INTERVAL}s -> $CSV_FILE)"
    ;;

  stop)
    if [[ -f "$PID_FILE" ]]; then
      PID="$(cat "$PID_FILE")"
      if kill -0 "$PID" 2>/dev/null; then
        kill "$PID" 2>/dev/null || true
        wait "$PID" 2>/dev/null || true
      fi
      rm -f "$PID_FILE"
      ROWS="$(($(wc -l < "$CSV_FILE" 2>/dev/null || echo 1) - 1))"
      echo "Stopped telemetry sampler ($ROWS samples recorded in $CSV_FILE)"
      if [[ -s "$ERR_FILE" ]]; then
        echo "Telemetry stderr:" >&2
        cat "$ERR_FILE" >&2
      fi
    fi
    ;;

  *)
    echo "Usage: $0 {start|stop} <metrics_dir> [interval_sec]" >&2
    exit 2
    ;;
esac
