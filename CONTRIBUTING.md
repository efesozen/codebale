# Contributing to codebale

Thanks for helping. Bug reports, fixes and small improvements are welcome.

## Before you start

- For a bug, open an issue with the command you ran, what you expected and what happened. A small directory that reproduces it helps most.
- For a new feature or a larger change, open an issue first so we can agree on the approach before you write the code.
- Report security problems privately, as described in [SECURITY.md](SECURITY.md), not in a public issue.

## Building and testing

You need Zig `0.17.1`.

```sh
zig build                     # debug build in zig-out/bin
zig build test --summary all  # run the tests
zig fmt build.zig src         # format the code
zig build -Doptimize=safe     # release build, as shipped
```

CI runs `zig fmt --check`, the tests and a smoke test on Linux, macOS and Windows.

## Pull requests

- Keep each pull request to one change, and explain why it is needed.
- Add a test for every bug fix and every new behaviour.
- Run `zig fmt` and `zig build test` before pushing.
- Do not add dependencies; codebale builds with the Zig standard library only.
- Update `README.md` when you change options, defaults or output.
- Add a line under `Unreleased` in `CHANGELOG.md` for changes users will notice.
- If you change `src/tokens.zig`, run `scripts/calibrate-tokens.py` on a few codebases before and after, and include both reports in the pull request.

By contributing, you agree that your contribution is licensed under the [MIT License](LICENSE).

## Releasing (maintainers)

Steps 1 and 2 are already done for `efesozen/codebale`; they are needed only for a fork.

1. Create a public repository named `homebrew-tap` under the same owner, with at least one commit.
2. Create a fine-grained token with *Contents: read and write* on that repository only, and save it in this repository as the `TAP_TOKEN` secret.
3. In `CHANGELOG.md`, rename `Unreleased` to the new version and date, add an empty `Unreleased` section, and update the links at the bottom. Set the same version in `build.zig.zon` and in the default of the `version` option in `build.zig`.
4. Commit, then push a version tag:

```sh
git tag -a v0.2.0 -m "codebale 0.2.0"
git push origin v0.2.0
```

The release workflow takes the release notes from the version's section in `CHANGELOG.md` and stops if there is none, then tests on Linux, macOS and Windows, builds six targets, publishes the GitHub release and updates the formula in the tap. To preview the notes, run `./scripts/release-notes.sh 0.2.0 efesozen/codebale`. Tags containing `-` (such as `v0.3.0-rc1`) are published as pre-releases and leave the tap unchanged; without their own section they use `Unreleased`, which must not be empty.
