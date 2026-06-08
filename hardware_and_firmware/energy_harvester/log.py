#!/usr/bin/env python3
"""Capture FXOS8700 sensor CSV over serial. Usage: python fxos_log.py [--port COM10]"""

import argparse, csv, sys, time
from datetime import datetime
from pathlib import Path

try:
    import serial
except ImportError:
    print("pip install pyserial", file=sys.stderr); raise

HEADER = ["seq","event","t_us","hall_edge_total","hall_level",
          "mag_x","mag_y","mag_z","accel_x","accel_y","accel_z"]
EVENTS = {"FXOS", "HALL"}

def ok(parts):
    if len(parts) != len(HEADER): return False
    try:
        int(parts[0]); int(parts[2]); int(parts[3]); int(parts[4])
        if parts[1] not in EVENTS: return False
        for i in range(5, 11): float(parts[i])
    except ValueError: return False
    return True

def main():
    p = argparse.ArgumentParser()
    p.add_argument("--port", default="COM10")
    p.add_argument("--baud", type=int, default=921600)
    args = p.parse_args()

    out = Path(datetime.now().strftime("fxos_log_%Y%m%d_%H%M%S.csv"))
    ser = serial.Serial(args.port, args.baud, timeout=0.1)
    ser.reset_input_buffer()
    print(f"Listening {args.port} -> {out.resolve()}")

    hdr_written = False; rows = 0; skipped = 0; t0 = 0.0; shown = 0
    with out.open("w", newline="", encoding="utf-8") as f:
        w = csv.writer(f)
        try:
            while True:
                raw = ser.readline()
                if not raw: continue
                line = raw.decode("utf-8", errors="replace").strip()
                if not line: continue
                if line.startswith("#"): print(line); continue
                parts = [x.strip() for x in line.split(",")]
                if parts == HEADER:
                    if not hdr_written: w.writerow(HEADER); f.flush(); hdr_written = True; print("Header OK")
                    continue
                if ok(parts):
                    if not hdr_written: w.writerow(HEADER); f.flush(); hdr_written = True
                    w.writerow(parts); rows += 1
                    if rows % 500 == 0: f.flush()
                    if time.time() - t0 >= 1.0: print(f"Rows: {rows} | skip: {skipped}", end="\r", flush=True); t0 = time.time()
                else:
                    skipped += 1
                    if shown < 5: print(f"Skip: {line[:120]!r}"); shown += 1
        except KeyboardInterrupt: print()
        finally: f.flush(); ser.close()
    print(f"\nSaved {out} ({rows} rows, {skipped} skipped)")

if __name__ == "__main__": main()