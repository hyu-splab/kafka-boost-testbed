#!/usr/bin/env python3
"""Print the PID of one matching Linux process."""

import argparse
import os
from pathlib import Path
import subprocess
import sys

from collect_resources import PROC, process_sample, process_stat_fields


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
    matches = []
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
            matches.append(int(entry.name))
    if len(matches) > 1:
        print("Ambiguous target PIDs:", *sorted(matches), file=sys.stderr)
        return None
    return matches[0] if matches else 0


def main():
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    target = parser.add_mutually_exclusive_group(required=True)
    target.add_argument("--target-pid", type=int)
    target.add_argument("--target-pid-file", type=Path)
    target.add_argument("--target-unit")
    target.add_argument("--target-arg", action="append", help="Exact argv token, repeat for AND matching")
    parser.add_argument("--with-start-ticks", action="store_true")
    args = parser.parse_args()
    if args.target_pid is not None and args.target_pid <= 0:
        parser.error("--target-pid must be positive")
    if args.target_arg and not all(args.target_arg):
        parser.error("--target-arg must be nonempty")
    if not sys.platform.startswith("linux"):
        parser.error("Linux /proc is required")
    try:
        pid = resolve_target(args)
        if pid is None:
            return 3
        if pid > 0:
            started, _, _ = process_sample(pid)
            print(f"{pid} {started}" if args.with_start_ticks else pid)
            return 0
    except (FileNotFoundError, ProcessLookupError) as error:
        if error.filename == "systemctl":
            print("systemctl is unavailable", file=sys.stderr)
            return 4
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        print(f"Cannot resolve target PID: {error}", file=sys.stderr)
        return 4
    print("Target process not found", file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main())
