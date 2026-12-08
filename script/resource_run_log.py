"""Write broker resource samples, events, and collector diagnostics."""

from contextlib import ExitStack
import csv
import fcntl
import os
from pathlib import Path
import sys
import time


def write_event(path, run_id=None, timestamp=None, event=None, car_count=None):
    with path.open("a", newline="", encoding="utf-8") as stream:
        fcntl.flock(stream, fcntl.LOCK_EX)
        writer = csv.writer(stream)
        if os.fstat(stream.fileno()).st_size == 0:
            writer.writerow(("run_id", "timestamp_unix_ms", "event", "target_car_count"))
        if event is not None:
            writer.writerow((run_id, timestamp, event, car_count))


def append_diagnostics(path, run_id, host):
    relay = True
    with path.open("a", encoding="utf-8", errors="backslashreplace") as stream:
        for line in sys.stdin.buffer:
            message = line.decode("utf-8", errors="backslashreplace").rstrip("\r\n")
            entry = f"[{run_id}] [{host}] {message}\n"
            fcntl.flock(stream, fcntl.LOCK_EX)
            stream.write(entry)
            stream.flush()
            fcntl.flock(stream, fcntl.LOCK_UN)
            if relay:
                try:
                    print(entry, end="", file=sys.stderr, flush=True)
                except BrokenPipeError:
                    relay = False


def write_samples(directory, run_id):
    with ExitStack() as stack:
        outputs = {}
        with ExitStack() as rollback:
            for name in ("host", "broker", "jvm-heap"):
                path = directory / f"{name}-{run_id}.csv"
                outputs[name] = stack.enter_context(path.open("x", newline=""))
                rollback.callback(path.unlink)
            rollback.pop_all()
        headers = {}
        ready = False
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
            if not ready and name == "host" and row != headers[name]:
                print("READY", flush=True)
                ready = True


def send_event(event, car_count):
    timestamp = time.time_ns() // 1000000
    print(f"event\t{timestamp}\t{event}\t{car_count}")


if __name__ == "__main__":
    action, *args = sys.argv[1:]
    try:
        if action == "events":
            write_event(Path(args[0]), *args[1:])
        elif action == "samples":
            write_samples(Path(args[0]), *args[1:])
        elif action == "diagnostics":
            append_diagnostics(Path(args[0]), *args[1:])
        elif action == "send-event":
            send_event(*args)
        elif action == "stop":
            print("stop")
        else:
            sys.exit(f"Unknown log action: {action}")
    except OSError as error:
        print(f"Resource monitor ({action}): {error}", file=sys.stderr, flush=True)
        if action == "samples":
            print("ERROR", flush=True)
        sys.exit(1)
