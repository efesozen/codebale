#!/usr/bin/env python3
"""Times codebale, repomix and code2prompt on one directory (macOS and Linux).

Each tool runs with its default settings, so secret checks are on for codebale
and repomix. Tools that are not on PATH are left out. The tools take turns in
every round, so a change in machine load affects them alike. They differ in
default excludes, so compare the output sizes as well as the times.
"""
import argparse, os, shutil, statistics, subprocess, sys, tempfile, time

COMMANDS = {
    "codebale": lambda d, o: ["codebale", d, "-o", o, "-q"],
    "repomix": lambda d, o: ["repomix", d, "-o", o, "--quiet"],
    "code2prompt": lambda d, o: ["code2prompt", d, "-O", o],
}


def run_once(command):
    start = time.perf_counter()
    process = subprocess.Popen(command, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    _, status, usage = os.wait4(process.pid, 0)
    seconds = time.perf_counter() - start
    process.returncode = os.waitstatus_to_exitcode(status)
    if process.returncode != 0:
        raise RuntimeError(f"exit code {process.returncode}: {' '.join(command)}")
    # ru_maxrss is in bytes on macOS and KiB on Linux.
    unit = 1 if sys.platform == "darwin" else 1024
    return seconds, usage.ru_maxrss * unit


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory")
    parser.add_argument("--runs", type=int, default=10)
    args = parser.parse_args()
    directory = os.path.abspath(args.directory)

    print("| Tool | Median time | Min–max | Peak memory | Output size |")
    print("|---|---|---|---|---|")
    with tempfile.TemporaryDirectory() as scratch:
        tools = {}
        for name, build in COMMANDS.items():
            if not shutil.which(name):
                print(f"{name}: not on PATH, skipped", file=sys.stderr)
                continue
            command = build(directory, os.path.join(scratch, name + ".out"))
            try:
                run_once(command)  # warm the file cache
            except RuntimeError as error:
                print(f"{name}: failed: {error}", file=sys.stderr)
                continue
            tools[name] = (command, [])
        for _ in range(args.runs):
            for command, samples in tools.values():
                samples.append(run_once(command))
        for name, (command, samples) in tools.items():
            times = [s[0] for s in samples]
            memory = max(s[1] for s in samples)
            size = os.path.getsize(os.path.join(scratch, name + ".out"))
            print(f"| {name} | {statistics.median(times):.2f} s | {min(times):.2f}–{max(times):.2f} s "
                  f"| {memory / 1e6:.0f} MB | {size / 1e6:.1f} MB |")


if __name__ == "__main__":
    main()
