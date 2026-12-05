#!/usr/bin/env python3
"""Times codebale, repomix and code2prompt on one directory (macOS and Linux).

Tools that are not on PATH are left out. The tools differ in default excludes
and token counting, so compare the output sizes as well as the times.
"""
import argparse, os, shutil, statistics, subprocess, sys, tempfile, time

COMMANDS = {
    "codebale": lambda d, o: ["codebale", d, "-o", o, "-q"],
    "repomix": lambda d, o: ["repomix", d, "-o", o, "--no-security-check", "--quiet"],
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
        for name, build in COMMANDS.items():
            if not shutil.which(name):
                print(f"{name}: not on PATH, skipped", file=sys.stderr)
                continue
            output = os.path.join(scratch, name + ".out")
            try:
                run_once(build(directory, output))  # warm the file cache
                samples = [run_once(build(directory, output)) for _ in range(args.runs)]
                size = os.path.getsize(output)
            except (RuntimeError, OSError) as error:
                print(f"{name}: failed: {error}", file=sys.stderr)
                continue
            times = [s[0] for s in samples]
            memory = max(s[1] for s in samples)
            print(f"| {name} | {statistics.median(times):.2f} s | {min(times):.2f}–{max(times):.2f} s "
                  f"| {memory / 1e6:.0f} MB | {size / 1e6:.1f} MB |")


if __name__ == "__main__":
    main()
