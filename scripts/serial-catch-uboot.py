#!/usr/bin/env python3
"""
Serial UART catcher for TP-Link Archer C5 v4 (ACT Fibernet U-Boot 5.0.0.0 / OpenWrt Failsafe).
Connects to /dev/ttyUSB0 at 115200 8N1, logs all output to /tmp/c5v4_uboot_catch.log,
and automatically sends '4' at the U-Boot menu to park at 'MT7620 #' (or 'f\\n' if OpenWrt Failsafe appears).

Usage:
  python3 ./scripts/serial-catch-uboot.py [--port /dev/ttyUSB0] [--mode uboot|failsafe]
"""

import argparse
import sys
import time
import serial


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", default="/dev/ttyUSB0")
    ap.add_argument("--baud", type=int, default=115200)
    ap.add_argument("--mode", choices=["uboot", "failsafe"], default="uboot")
    ap.add_argument("--log", default="/tmp/c5v4_uboot_catch.log")
    ap.add_argument("--timeout", type=int, default=300)
    args = ap.parse_args()

    ser = serial.Serial(args.port, args.baud, timeout=0.1)
    print(f"Listening on {args.port} @ {args.baud} (mode={args.mode}, log={args.log})...")
    buf = b""
    sent = 0
    last_send = 0.0
    start = time.time()

    with open(args.log, "wb") as f:
        f.write(f"=== CATCHER STARTED (mode={args.mode}) ===\n".encode())
        f.flush()
        while time.time() - start < args.timeout:
            data = ser.read(4096)
            if data:
                f.write(data)
                f.flush()
                sys.stdout.buffer.write(data)
                sys.stdout.buffer.flush()
                buf = (buf + data)[-4096:]
                now = time.time()

                if args.mode == "uboot":
                    if b"MT7620 #" in buf:
                        print("\n=== CAUGHT U-BOOT PROMPT (MT7620 #) ===")
                        break
                    if any(k in buf for k in (b"Ralink UBoot", b"Please choose", b"4: Entr", b"U-Boot")):
                        if sent < 20 and (now - last_send) > 0.08:
                            ser.write(b"4")
                            sent += 1
                            last_send = now
                else:
                    if b"root@(none):/#" in buf or b"root@OpenWrt:/#" in buf:
                        print("\n=== CAUGHT FAILSAFE SHELL ===")
                        break
                    if b"Press the [f] key" in buf or b"failsafe" in buf.lower():
                        if sent < 25 and (now - last_send) > 0.15:
                            ser.write(b"f\n")
                            sent += 1
                            last_send = now
            time.sleep(0.02)

    ser.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
