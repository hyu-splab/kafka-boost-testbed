"""Append experiment events and collector diagnostics under file locks."""

from contextlib import ExitStack
import csv
import fcntl
import os
from pathlib import Path
import sys
import time


def write_event(path, run_id=None, event=None, car_count=None):
    with path.open("a", newline="", encoding="utf-8") as stream:
        fcntl.flock(stream, fcntl.LOCK_EX)
        writer = csv.writer(stream)
        if os.fstat(stream.fileno()).st_size == 0:
            writer.writerow(("run_id", "timestamp_unix_ms", "event", "target_car_count"))
        if event is not None:
            writer.writerow((run_id, time.time_ns() // 1000000, event, car_count))


def append_diagnostics(path, run_id, host):
    with path.open("a", encoding="utf-8", errors="backslashreplace") as stream:
        for line in sys.stdin.buffer:
            message = line.decode("utf-8", errors="backslashreplace").rstrip("\r\n")
            fcntl.flock(stream, fcntl.LOCK_EX)
            stream.write(f"[{run_id}] [{host}] {message}\n")
            stream.flush()
            fcntl.flock(stream, fcntl.LOCK_UN)


def write_samples(directory, run_id):
    with ExitStack() as stack:
        outputs = {
            name: stack.enter_context((directory / f"{name}-{run_id}.csv").open("x", newline=""))
            for name in ("host", "broker", "jvm-heap")
        }
        headers = {}
        for line in sys.stdin:
            name, _, row = line.partition(" ")
            if name not in outputs:
                print(f"Unexpected monitor output: {line.rstrip()}", file=sys.stderr)
                continue
            if name in headers and row == headers[name]:
                continue
            if name not in headers:
                headers[name] = row
            outputs[name].write(row)
            outputs[name].flush()


if __name__ == "__main__":
    action, filename, *args = sys.argv[1:]
    if action == "events":
        write_event(Path(filename), *args)
    elif action == "samples":
        write_samples(Path(filename), *args)
    elif action == "diagnostics":
        append_diagnostics(Path(filename), *args)
    else:
        sys.exit(f"Unknown log action: {action}")
