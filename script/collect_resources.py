#!/usr/bin/env python3
"""Sample Linux host or individual process resources into CSV."""

import argparse
import csv
import math
import os
from pathlib import Path
import signal
import socket
import sys
import threading
import time

PROC = Path("/proc")


def process_stat_fields(pid):
    # The parenthesized process name may itself contain spaces and parentheses.
    return (PROC / str(pid) / "stat").read_text(errors="replace").rsplit(")", 1)[1].split()


def host_cpu():
    with (PROC / "stat").open() as stream:
        ticks = list(map(int, stream.readline().split()[1:9]))
    return sum(ticks), ticks[3], ticks[4]


def host_memory():
    values = {}
    with (PROC / "meminfo").open() as stream:
        for line in stream:
            key, value = line.split(":", 1)
            if key in ("MemTotal", "MemAvailable"):
                values[key] = int(value.split()[0])
    used = values["MemTotal"] - values["MemAvailable"]
    return used / 1024, 100 * used / values["MemTotal"]


def process_sample(pid):
    fields = process_stat_fields(pid)
    if fields[0] == "Z":
        raise ProcessLookupError(pid)
    return int(fields[19]), int(fields[11]) + int(fields[12]), int(fields[21])


def add_sampling_options(parser):
    parser.add_argument("--stream-name", choices=("host", "broker", "jvm-heap"), help=argparse.SUPPRESS)
    parser.add_argument("--output", required=True, help="CSV path, or - for stdout")
    parser.add_argument("--epoch-size-ms", type=float, default=1000)
    parser.add_argument("--interval", type=float, default=1, metavar="SEC")


def validate_sampling_options(parser, args):
    if not math.isfinite(args.interval) or args.interval <= 0:
        parser.error("--interval must be positive and finite")
    if not math.isfinite(args.epoch_size_ms) or args.epoch_size_ms < 1:
        parser.error("--epoch-size-ms must be finite and at least 1")
    if args.target_pid is not None and args.target_pid <= 0:
        parser.error("--target-pid must be positive")
    if not sys.platform.startswith("linux"):
        parser.error("Linux /proc is required")


def csv_output(path):
    return sys.stdout if path == "-" else open(path, "x", newline="")


def write_csv_row(writer, row, stream_name):
    if stream_name:
        row = [f"{stream_name} {row[0]}", *row[1:]]
    writer.writerow(row)


def timestamp_columns(epoch_size_ms, hostname):
    timestamp = time.time_ns() // 1000000
    seconds, milliseconds = divmod(timestamp // epoch_size_ms * epoch_size_ms, 1000)
    return [f"{seconds}.{milliseconds:03d}", timestamp, hostname]


TIME_HEADER = ["SecondEpoch", "timestamp_unix_ms", "hostname"]
PROCESS_HEADER = ["target_pid", "target_start_ticks"]


def host_samples():
    previous = None
    while True:
        current = host_cpu()
        cpu = iowait = None
        if previous:
            total, idle, wait = (a - b for a, b in zip(current, previous))
            if total > 0:
                wait = max(0, min(wait, total - idle))
                cpu = 100 * (total - idle - wait) / total
                iowait = 100 * wait / total
        previous = current
        yield [cpu, iowait, *host_memory()]


def process_samples(pid):
    started, previous_ticks, pages = process_sample(pid)
    previous_time = time.monotonic()
    previous_host_ticks, _, _ = host_cpu()
    tick_rate = os.sysconf("SC_CLK_TCK")
    page_mib = os.sysconf("SC_PAGE_SIZE") / 1048576
    yield [pid, started, None, pages * page_mib, None]
    while True:
        try:
            current_start, ticks, pages = process_sample(pid)
        except (FileNotFoundError, ProcessLookupError):
            return
        if current_start != started:
            return
        now = time.monotonic()
        host_ticks, _, _ = host_cpu()
        process_delta = ticks - previous_ticks
        host_delta = host_ticks - previous_host_ticks
        cpu = 100 * process_delta / (tick_rate * (now - previous_time))
        cpu_host_pct = 100 * process_delta / host_delta if host_delta > 0 else None
        yield [pid, started, cpu, pages * page_mib, cpu_host_pct]
        previous_ticks, previous_time = ticks, now
        previous_host_ticks = host_ticks


def main():
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    add_sampling_options(parser)
    parser.add_argument("--target-pid", type=int, help="Collect only this process's CPU and RSS")
    args = parser.parse_args()
    validate_sampling_options(parser, args)

    if args.target_pid is None:
        header = ["host_cpu_pct", "host_iowait_pct", "host_mem_used_mib", "host_mem_used_pct"]
        samples = host_samples()
    else:
        header = PROCESS_HEADER + ["target_cpu_pct", "target_rss_mib", "target_cpu_host_pct"]
        samples = process_samples(args.target_pid)

    stop = threading.Event()
    for sig in (signal.SIGINT, signal.SIGTERM):
        signal.signal(sig, lambda *_: stop.set())
    hostname = socket.gethostname()
    deadline = time.monotonic()
    with csv_output(args.output) as output:
        writer = csv.writer(output)
        write_csv_row(writer, TIME_HEADER + header, args.stream_name)
        while not stop.is_set():
            timestamp = timestamp_columns(int(args.epoch_size_ms), hostname)
            row = next(samples, None)
            if row is None:
                break
            write_csv_row(writer, timestamp + row, args.stream_name)
            output.flush()
            deadline += args.interval
            now = time.monotonic()
            if deadline <= now:
                deadline = now + args.interval
            stop.wait(deadline - now)


if __name__ == "__main__":
    try:
        main()
    except OSError as error:
        sys.exit(str(error))
