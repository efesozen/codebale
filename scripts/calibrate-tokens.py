#!/usr/bin/env python3
"""Compare codebale's token estimate with real tokenizers, and refit its weights.

    pip install tiktoken                      # o200k_base, cl100k_base
    pip install tokenizers numpy scipy        # optional: --hf and --fit
    ./scripts/calibrate-tokens.py zig-out/bin/codebale DIR... [--hf tokenizer.json] [--fit]

For every directory, codebale --list gives the files and their estimates. Up to
--per-lang files per language are sampled and tokenized. The report shows, per
language and tokenizer, the ratio of estimated to real tokens for all sampled
files together and the 10th to 90th percentile per file. Ratios above 1 mean
the estimate is high, which is the safe side for --max-tokens.

--fit mirrors src/tokens.zig in Python, fits its weights by non-negative least
squares on relative error (each language weighted equally) against the largest
count of the tokenizers, adds the --margin, and prints the weights for the
Weights struct in src/tokens.zig.
"""
import argparse
import collections
import math
import os
import random
import subprocess

import tiktoken

LANGS = {
    ".zig": "zig", ".c": "c", ".h": "c", ".ts": "ts", ".tsx": "ts", ".js": "js", ".mjs": "js",
    ".cjs": "js", ".jsx": "js", ".py": "python", ".go": "go", ".rs": "rust", ".java": "java",
    ".md": "markdown", ".json": "json", ".yaml": "yaml", ".yml": "yaml", ".toml": "toml",
    ".css": "css", ".html": "html", ".sh": "shell", ".sql": "sql",
}
WEIGHTS = ["letter_run", "letter_char", "digit_run", "digit_char", "punct_run", "punct_char",
           "high_char", "space_run", "space_char", "newline_run"]


def char_class(byte):
    if 65 <= byte <= 90 or 97 <= byte <= 122:
        return "letter"
    if 48 <= byte <= 57:
        return "digit"
    if byte in (9, 13, 32):
        return "space"
    if byte == 10:
        return "newline"
    return "high" if byte >= 0x80 else "punct"


CLASSES = [char_class(b) for b in range(256)]


def features(data):
    """The run and character counts that src/tokens.zig weighs."""
    f = dict.fromkeys(WEIGHTS, 0)
    i, n = 0, len(data)
    while i < n:
        c, start = CLASSES[data[i]], i
        i += 1
        if c == "letter":  # camelCase starts a new run
            while i < n and CLASSES[data[i]] == "letter" and not (65 <= data[i] <= 90 and 97 <= data[i - 1] <= 122):
                i += 1
        else:
            while i < n and CLASSES[data[i]] == c:
                i += 1
        length = i - start
        if c == "high":
            f["high_char"] += length
        elif c == "newline":
            f["newline_run"] += 1
        elif c == "space":
            if length > 1:
                f["space_run"] += 1
                f["space_char"] += length
        else:
            f[c + "_run"] += 1
            f[c + "_char"] += length
    return [f[w] for w in WEIGHTS]


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("codebale")
    ap.add_argument("dirs", nargs="+")
    ap.add_argument("--hf", help="a Hugging Face tokenizer.json to compare as well")
    ap.add_argument("--per-lang", type=int, default=400)
    ap.add_argument("--fit", action="store_true")
    ap.add_argument("--margin", type=float, default=1.10)
    args = ap.parse_args()

    counters = {name: (lambda e: lambda t: len(e.encode(t, disallowed_special=())))(tiktoken.get_encoding(name))
                for name in ("o200k_base", "cl100k_base")}
    if args.hf:
        from tokenizers import Tokenizer
        hf = Tokenizer.from_file(args.hf)
        counters[os.path.basename(os.path.dirname(os.path.abspath(args.hf))) or "hf"] = \
            lambda t: len(hf.encode(t, add_special_tokens=False).ids)

    by_lang = collections.defaultdict(list)
    for root in args.dirs:
        out = subprocess.run([args.codebale, "--list", "--no-redact", "-q", root],
                             capture_output=True, text=True, check=True).stdout
        for line in out.splitlines():
            estimate, path = int(line[:8]), line[11:]
            lang = LANGS.get(os.path.splitext(path)[1].lower())
            if lang:
                by_lang[lang].append((os.path.join(root, path), estimate))

    random.seed(1)
    rows = []
    for lang, files in sorted(by_lang.items()):
        for path, estimate in random.sample(files, min(args.per_lang, len(files))):
            data = open(path, "rb").read()
            text = data.decode("utf-8", errors="replace")
            counts = {name: count(text) for name, count in counters.items()}
            if max(counts.values()) >= 50:  # tiny files are dominated by rounding
                rows.append((lang, estimate, counts, data))

    print(f"{len(rows)} files; ratio estimate/real, total and p10-p90 per file")
    report(rows, list(counters), lambda row: row[1])

    if args.fit:
        fit(rows, list(counters), args.margin)


def report(rows, names, estimate):
    langs = sorted({r[0] for r in rows})
    print(f"{'':10}{'files':>6}" + "".join(f"{n:>24}" for n in names))
    for lang in langs + ["ALL"]:
        sel = [r for r in rows if lang in ("ALL", r[0])]
        line = f"{lang:10}{len(sel):>6}"
        for n in names:
            ratios = sorted(estimate(r) / r[2][n] for r in sel)
            total = sum(estimate(r) for r in sel) / sum(r[2][n] for r in sel)
            p = lambda q: ratios[int(q * (len(ratios) - 1))]
            line += f"{total:>12.2f}  {p(.1):.2f}-{p(.9):.2f}"
        print(line)


def fit(rows, names, margin):
    import numpy as np
    from scipy.optimize import nnls

    x = np.array([features(r[3]) for r in rows], float)
    target = np.array([max(r[2].values()) for r in rows], float)
    langs = [r[0] for r in rows]
    per_lang = collections.Counter(langs)
    w = np.array([1 / (t * math.sqrt(per_lang[lang])) for t, lang in zip(target, langs)])
    coef, _ = nnls(x * w[:, None], target * w)
    weights = [math.ceil(c * margin * 1000) for c in coef]
    print(f"\nfitted weights, x{margin} margin, in thousandths of a token:")
    for name, value in zip(WEIGHTS, weights):
        print(f"    {name}: usize = {value},")
    fitted = {id(r): math.ceil(sum(f * v for f, v in zip(xr, weights)) / 1000) for r, xr in zip(rows, x)}
    print("\nwith these weights:")
    report(rows, names, lambda r: fitted[id(r)])


if __name__ == "__main__":
    main()
