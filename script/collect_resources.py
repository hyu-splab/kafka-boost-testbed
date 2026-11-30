#!/usr/bin/env python3
"""Sample Linux host and optional process resources into CSV."""

import argparse
import csv
import math
import os
from pathlib import Path
import signal
import socket
import subprocess
import sys
import threading
import time

PROC = Path("/proc")


def process_stat_fields(pid):
    # The parenthesized process name may itself contain spaces and parentheses.
    return (PROC / str(pid) / "stat").read_text(errors="replace").rsplit(")", 1)[1].split()


def collector_process_tree():
    excluded = {os.getpid()}
    pid = os.getppid()
    while pid > 0 and pid not in excluded:
        excluded.add(pid)
        try:
            pid = int(process_stat_fields(pid)[1])
        except OSError:
            break
    return excluded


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


def resolve_target(args):
    if args.target_pid:
        return args.target_pid
    if args.target_pid_file:
        return int(args.target_pid_file.read_text().strip())
    if args.target_unit:
        result = subprocess.run(
            ["systemctl", "show", "--property=MainPID", "--value", "--", args.target_unit],
            check=True, capture_output=True, text=True, timeout=2,
        )
        return int(result.stdout.strip())

    required = {os.fsencode(arg) for arg in args.target_arg}
    # The launch wrapper also receives the selector tokens on its command line.
    excluded = collector_process_tree()
    matched = None
    for entry in PROC.iterdir():
        if not entry.name.isdecimal() or int(entry.name) in excluded:
            continue
        try:
            argv = (entry / "cmdline").read_bytes().rstrip(b"\0").split(b"\0")
        except OSError:
            continue
        # Selector values in another collector or its wrapper are search
        # parameters. Only match independent occurrences of those tokens.
        candidate_args = {
            arg for index, arg in enumerate(argv)
            if index == 0 or argv[index - 1] != b"--target-arg"
        }
        if required.issubset(candidate_args):
            if matched is not None:
                return None
            matched = int(entry.name)
    return matched or 0


def process_sample(pid):
    fields = process_stat_fields(pid)
    if fields[0] == "Z":
        raise ProcessLookupError(pid)
    return int(fields[19]), int(fields[11]) + int(fields[12]), int(fields[21])


def main():
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--output", required=True, help="CSV path, or - for stdout")
    parser.add_argument("--epoch-size-ms", type=float, default=1000,
                        help="Width of the SecondEpoch bucket in milliseconds")
    parser.add_argument("--interval", type=float, default=1, metavar="SEC")
    target = parser.add_mutually_exclusive_group()
    target.add_argument("--target-pid", type=int)
    target.add_argument("--target-pid-file", type=Path)
    target.add_argument("--target-unit")
    target.add_argument("--target-arg", action="append", help="Exact argv token, repeat for AND matching")
    args = parser.parse_args()
    if not math.isfinite(args.interval) or args.interval <= 0:
        parser.error("--interval must be positive and finite")
    if not math.isfinite(args.epoch_size_ms) or args.epoch_size_ms < 1:
        parser.error("--epoch-size-ms must be finite and at least 1")
    epoch_size_ms = int(args.epoch_size_ms)
    if args.target_pid is not None and args.target_pid <= 0:
        parser.error("--target-pid must be positive")
    if not sys.platform.startswith("linux"):
        parser.error("Linux /proc is required")

    stop = threading.Event()
    for sig in (signal.SIGINT, signal.SIGTERM):
        signal.signal(sig, lambda *_: stop.set())
    hostname = socket.gethostname()
    tick_rate = os.sysconf("SC_CLK_TCK")
    page_mib = os.sysconf("SC_PAGE_SIZE") / 1048576
    previous_host = previous_target = fixed_start = None
    has_target = bool(args.target_pid or args.target_pid_file or args.target_unit or args.target_arg)
    deadline = time.monotonic()
    output = sys.stdout if args.output == "-" else open(args.output, "x", newline="")
    with output:
        writer = csv.writer(output)
        writer.writerow(["SecondEpoch", "timestamp_unix_ms", "hostname", "host_cpu_pct", "host_iowait_pct",
                         "host_mem_used_mib", "host_mem_used_pct", "target_pid",
                         "target_cpu_pct", "target_rss_mib", "target_status"])
        while not stop.is_set():
            timestamp = time.time_ns() // 1000000
            current_host = host_cpu()
            cpu = iowait = None
            if previous_host:
                total, idle, wait = (a - b for a, b in zip(current_host, previous_host))
                if total > 0:
                    wait = max(0, min(wait, total - idle))
                    cpu = 100 * (total - idle - wait) / total
                    iowait = 100 * wait / total
            previous_host = current_host

            pid = process_cpu = rss = sample = None
            status = "disabled"
            if has_target:
                try:
                    resolved = resolve_target(args)
                    if resolved is None:
                        status = "ambiguous"
                    elif resolved <= 0:
                        status = "not_found"
                    else:
                        started, ticks, pages = process_sample(resolved)
                        now = time.monotonic()
                        if args.target_pid and fixed_start is not None and fixed_start != started:
                            raise ProcessLookupError(resolved)
                        fixed_start = started
                        pid, rss, status = resolved, pages * page_mib, "ok"
                        sample = (pid, started, ticks, now)
                        if previous_target and sample[:2] == previous_target[:2]:
                            process_cpu = 100 * (ticks - previous_target[2]) / (
                                tick_rate * (now - previous_target[3])
                            )
                except (FileNotFoundError, ProcessLookupError):
                    status = "not_found"
                except (OSError, ValueError, subprocess.SubprocessError):
                    status = "unavailable"
            previous_target = sample
            epoch_ms = timestamp // epoch_size_ms * epoch_size_ms
            seconds, milliseconds = divmod(epoch_ms, 1000)
            second_epoch = f"{seconds}.{milliseconds:03d}"
            writer.writerow([second_epoch, timestamp, hostname, cpu, iowait, *host_memory(),
                             pid, process_cpu, rss, status])
            output.flush()
            deadline += args.interval
            now = time.monotonic()
            if deadline <= now:
                deadline = now + args.interval
            stop.wait(deadline - now)


if __name__ == "__main__":
    main()
