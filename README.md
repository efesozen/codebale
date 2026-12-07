# codebale

[![CI](https://github.com/efesozen/codebale/actions/workflows/ci.yml/badge.svg)](https://github.com/efesozen/codebale/actions/workflows/ci.yml)

Pack a codebase into one prompt-ready file for local LLMs and AI agents. A single native binary written in Zig, with no runtime dependencies.

## Install

```sh
brew install efesozen/tap/codebale
```

Prebuilt binaries for macOS, Linux and Windows (aarch64 and x86_64) are on the [releases page](https://github.com/efesozen/codebale/releases).

## Usage

```sh
codebale ~/project -o context.xml
codebale ~/project -t 32k --top 10 -f markdown -o context.md
codebale ~/project -i 'src/' -e '*.test.ts' --list
```

Run `codebale --help` for every option.

## Example

A small project with a `README.md`, `src/main.zig` and a `.env` file:

```console
$ codebale hello
<repository>
<files_list>
README.md
src/main.zig
</files_list>
<file path="README.md"><![CDATA[
# hello

Prints a greeting.
]]></file>
<file path="src/main.zig"><![CDATA[
const std = @import("std");

pub fn main() void {
    std.debug.print("hello\n", .{});
}
]]></file>
</repository>
packed 2 files, ~146 tokens (estimate)
```

The `.env` file is skipped by default. The last line goes to stderr, so `codebale hello > context.xml` writes only the packed files. To see what would be packed, with estimated tokens per file:

```console
$ codebale hello --list
       8   README.md
      30   src/main.zig
packed 2 files, ~146 tokens (estimate)
```

## What it does

- Applies nested `.gitignore` files, the parent repository's rules, `.git/info/exclude` and `.codebaleignore`.
- Skips lock files, `node_modules`, `.env` files, private keys, credential files for common cloud and package tools (matched by file name, ignoring case), binaries, and files over 1 MiB.
- Replaces well-known key formats found inside files (AWS, GitHub, GitLab, Slack, Stripe, Google, OpenAI and Anthropic keys, and PEM private keys) with `[REDACTED <kind>]`, and reports each one on stderr with file and line. `--no-redact` turns this off.
- Writes XML, Markdown or plain text. XML output is well-formed: file contents go in CDATA sections, so a file cannot close its own element.
- Fits the output to a token budget, preferring READMEs, manifests and shallow files.

## Performance

Packing the `lib` directory of a Zig installation (19,136 files packed, 168.7 MB of output):

| Median time | Min–max | Peak memory |
|---|---|---|
| 0.55 s | 0.49–0.60 s | 200 MB |

Apple M1 Pro, macOS 26.5.1, release build (ReleaseSafe) with Zig 0.17.1, 10 runs after one warm-up run (warm file cache). The first, cold run can take several seconds.

| Target (aarch64 macOS / x86_64 Linux / x86_64 Windows) | Binary size |
|---|---|
| Uncompressed | 355 KB / 460 KB / 726 KB |

To measure on your own code, including `repomix` and `code2prompt` if they are on your `PATH`:

```sh
./scripts/bench.py path/to/project
```

The tools use different default excludes and count tokens differently, so compare output sizes along with times.

## Limitations

- Token counts are an estimate, not a real tokenizer. On open-source code in 16 languages it comes out 10–17% above the counts of `o200k_base`, `cl100k_base` and Qwen2.5 overall, and between 1.01 and 1.22 times the real count for 80% of files. Single files can be lower, mostly short configuration files full of unusual words, and prose in languages other than English, especially with `cl100k_base`. To measure on your own code, see `scripts/calibrate-tokens.py`.
- Secret filtering covers file names and the key formats listed above. Passwords, database URLs, AWS secret access keys and other secrets without a distinctive format end up in the output. See [SECURITY.md](SECURITY.md).
- The global gitignore is not read, and tracked files that match an ignore rule are left out.
- Contents are written as they are. The XML output is not well-formed if a file contains invalid UTF-8 or control characters other than tab, line feed and carriage return.
- An ignore file that cannot be read, or is larger than 1 MiB, stops the run instead of being skipped.

## Building from source

Requires Zig `0.17.1`.

```sh
zig build -Doptimize=safe
zig build test
```

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). To report a security problem, see [SECURITY.md](SECURITY.md).

## License

[MIT](LICENSE)
