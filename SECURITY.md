# Security policy

## Supported versions

Security fixes go into the latest release only.

## Reporting a vulnerability

Please do not open a public issue. Use GitHub's private vulnerability reporting instead: on the repository's **Security** tab, choose **Report a vulnerability**.

Include the codebale version (`codebale --version`), your operating system, the command you ran and, if possible, a small directory that reproduces the problem.

## What codebale protects, and what it does not

codebale writes files from a directory into one output that is usually sent to a language model. Treat that output as you would treat the files themselves.

- **Secret filtering is a safety net, not a scanner.** It works in two ways:
  - By file name: `.env` files, private keys, key stores and credential files for common cloud and package tools are skipped (see `default_excludes` in `src/scan.zig`). `--no-default-excludes` turns this off.
  - By content: keys with a well-known format are replaced with `[REDACTED <kind>]` and reported on stderr with file and line. These are AWS access key IDs, GitHub, GitLab and Slack tokens, Stripe secret keys, Google, OpenAI and Anthropic API keys, and PEM private keys (see `src/redact.zig`). `--no-redact` turns this off.

  Passwords, database URLs, AWS secret access keys and other secrets without a distinctive format are **not** detected and end up in the output. Review the output before you share it, or run a dedicated scanner such as gitleaks on the directory.
- If an ignore file (`.gitignore`, `.codebaleignore`, `.git/info/exclude`) cannot be read or is larger than 1 MiB, codebale stops rather than packing files that the file might have excluded.
- Apart from redaction, file contents are written as they are. In XML output they go in CDATA sections and in Markdown output in fences longer than any run of backticks in the file, so a file cannot close its own block. Plain text output has no such protection. File names are escaped.
- Symbolic links are not followed.

Reports of a file or key format that should clearly be treated as secret but is packed by default are welcome.
