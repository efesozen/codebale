# Changelog

All notable changes to this project are documented here. The format is based on
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project uses
[Semantic Versioning](https://semver.org/).

## [Unreleased]

## [0.3.0] - 2026-12-07

### Changed

- The token estimate is calibrated against `o200k_base`, `cl100k_base` and
  Qwen2.5 on open-source code in 16 languages. It used to come out about 30%
  above the real count; it now comes out 10–17% above it, so `--max-tokens`
  fits more files, while 80% of files are still estimated at 1.01 to 1.22
  times their real count. `scripts/calibrate-tokens.py` measures the estimate
  on any directory and can refit the weights.

## [0.2.0] - 2026-12-07

### Added

- Well-known key formats inside files are replaced with `[REDACTED <kind>]`
  and reported on stderr with file and line: AWS access key IDs, GitHub,
  GitLab and Slack tokens, Stripe secret keys, Google, OpenAI and Anthropic
  API keys, and PEM private keys, including keys stored with escaped newlines
  in JSON credential files. `--no-redact` turns this off.

### Changed

- XML output puts file contents in CDATA sections, so a file that contains
  `</file>` or other markup can no longer break the structure, and XML parsers
  can read the output. A `]]>` in a file is split across two sections.

## [0.1.0] - 2026-12-07

First release.

### Added

- Pack a directory into one XML, Markdown or plain text file (`-f`).
- Apply nested `.gitignore` files, the parent repository's rules,
  `.git/info/exclude` and `.codebaleignore`.
- Skip lock files, `node_modules`, `.env` files, private keys, credential files
  for common cloud and package tools, binaries and files over 1 MiB by default
  (`--no-default-excludes`, `--max-file-size`).
- Fit the output to a token budget (`-t 32k`), preferring READMEs, manifests
  and shallow files.
- Filter paths with `-i` and `-e` globs.
- List estimated tokens per file (`--list`) and report the largest files
  (`--top`).
- Read files in parallel (`-j`).
- Prebuilt binaries for macOS, Linux and Windows (aarch64 and x86_64), and a
  Homebrew tap: `brew install efesozen/tap/codebale`.

[Unreleased]: https://github.com/efesozen/codebale/compare/v0.3.0...HEAD
[0.3.0]: https://github.com/efesozen/codebale/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/efesozen/codebale/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/efesozen/codebale/releases/tag/v0.1.0
