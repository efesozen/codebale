# Security policy

## Supported versions

Security fixes go into the latest release only.

## Reporting a vulnerability

Please do not open a public issue. Use GitHub's private vulnerability reporting instead: on the repository's **Security** tab, choose **Report a vulnerability**.

Include the codebale version (`codebale --version`), your operating system, the command you ran and, if possible, a small directory that reproduces the problem. You should get a first reply within a week.

## What codebale protects, and what it does not

codebale writes files from a directory into one output that is usually sent to a language model. Treat that output as you would treat the files themselves.

- **Secret filtering is by file name only.** `.env` files, private keys, key stores and credential files for common cloud and package tools are skipped by default (see `default_excludes` in `src/scan.zig`). Passwords or keys written inside ordinary source files are **not** detected and end up in the output. Review the output, or use `--list`, before you share it.
- `--no-default-excludes` turns this filtering off.
- If an ignore file (`.gitignore`, `.codebaleignore`, `.git/info/exclude`) cannot be read or is larger than 1 MiB, codebale stops rather than packing files that the file might have excluded.
- File contents are written as they are. A file can contain text that looks like the output's own markup, for example `</file>` in XML output. File names are escaped.
- Symbolic links are not followed.

Reports that a file which should clearly be treated as secret is packed by default are welcome.
