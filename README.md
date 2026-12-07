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
<file path="README.md">
# hello

Prints a greeting.
</file>
<file path="src/main.zig">
const std = @import("std");

pub fn main() void {
    std.debug.print("hello\n", .{});
}
</file>
</repository>
packed 2 files, ~150 tokens (estimate)
```

The `.env` file is skipped by default. The last line goes to stderr, so `codebale hello > context.xml` writes only the packed files. To see what would be packed, with estimated tokens per file:

```console
$ codebale hello --list
       9   README.md
      41   src/main.zig
packed 2 files, ~150 tokens (estimate)
```

## What it does

- Applies nested `.gitignore` files, the parent repository's rules, `.git/info/exclude` and `.codebaleignore`.
- Skips lock files, `node_modules`, `.env` files, private keys, credential files for common cloud and package tools (matched by file name, ignoring case), binaries, and files over 1 MiB.
- Writes XML, Markdown or plain text.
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

- Token counts are a heuristic estimate that has not been calibrated against a real tokenizer. Leave headroom in `--max-tokens`.
- Secret filtering is by file name only. Keys written inside source files end up in the output.
- The global gitignore is not read, and tracked files that match an ignore rule are left out.
- File contents are written as they are, not XML-escaped, so a file can contain text that looks like markup. File names are escaped.
- An ignore file that cannot be read, or is larger than 1 MiB, stops the run instead of being skipped.

## Building from source

Requires Zig `0.17.1`.

```sh
zig build -Doptimize=safe
zig build test
```

## Releasing

1. Create a public repository named `homebrew-tap` under the same owner, with at least one commit.
2. Create a fine-grained token with *Contents: read and write* on that repository only, and save it in this repository as the `TAP_TOKEN` secret.
3. Push a version tag:

```sh
git tag v0.1.0
git push origin v0.1.0
```

The release workflow tests on Linux, macOS and Windows, builds six targets, publishes the GitHub release and updates the formula in the tap. Tags containing `-` (such as `v0.1.0-rc1`) are published as pre-releases and leave the tap unchanged.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). To report a security problem, see [SECURITY.md](SECURITY.md).

## License

[MIT](LICENSE)
