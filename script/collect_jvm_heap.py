#!/usr/bin/env python3
"""Sample the used heap of one HotSpot JVM with jstat -gc."""

import argparse
import csv
import math
import signal
import socket
import subprocess
import sys

from collect_resources import (
    PROCESS_HEADER,
    TIME_HEADER,
    add_sampling_options,
    csv_output,
    process_sample,
    timestamp_columns,
    validate_sampling_options,
    write_csv_row,
)

USED_COLUMNS = ("S0U", "S1U", "EU", "OU")


def heap_samples(lines):
    header = next(lines, "").split()
    if not all(column in header for column in USED_COLUMNS):
        raise ValueError("jstat -gc did not report the required heap columns")
    indices = [header.index(column) for column in USED_COLUMNS]
    for line in lines:
        values = line.split()
        if not values or values == header:
            continue
        try:
            used = [float(values[index]) for index in indices]
        except (IndexError, ValueError) as error:
            raise ValueError("jstat -gc returned unsupported heap values") from error
        if any(not math.isfinite(value) or value < 0 for value in used):
            raise ValueError("jstat -gc returned invalid heap values")
        yield sum(used) / 1024


def stop_collection(*_):
    raise KeyboardInterrupt


def main():
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    add_sampling_options(parser)
    parser.add_argument("--target-pid", required=True, type=int)
    args = parser.parse_args()
    validate_sampling_options(parser, args)

    pid = args.target_pid
    started, _, _ = process_sample(pid)
    interval_ms = max(1, round(args.interval * 1000))
    hostname = socket.gethostname()
    for sig in (signal.SIGINT, signal.SIGTERM):
        signal.signal(sig, stop_collection)
    with csv_output(args.output) as output:
        writer = csv.writer(output)
        write_csv_row(writer, TIME_HEADER + PROCESS_HEADER + ["jvm_heap_used_mib"], args.stream_name)
        output.flush()
        child = subprocess.Popen(
            ["jstat", "-gc", str(pid), str(interval_ms)],
            stdout=subprocess.PIPE, stdin=subprocess.DEVNULL, text=True,
        )
        try:
            for used in heap_samples(child.stdout):
                timestamp = timestamp_columns(int(args.epoch_size_ms), hostname)
                try:
                    current_start, _, _ = process_sample(pid)
                except (FileNotFoundError, ProcessLookupError):
                    break
                if current_start != started:
                    break
                write_csv_row(writer, timestamp + [pid, started, used], args.stream_name)
                output.flush()
            else:
                if child.wait():
                    raise RuntimeError(f"jstat exited with status {child.returncode}")
        finally:
            for sig in (signal.SIGINT, signal.SIGTERM):
                signal.signal(sig, signal.SIG_IGN)
            child.stdout.close()
            child.terminate()
            try:
                child.wait(timeout=2)
            except subprocess.TimeoutExpired:
                child.kill()
                child.wait()


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        pass
    except (OSError, RuntimeError, ValueError) as error:
        sys.exit(str(error))
