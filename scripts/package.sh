#!/usr/bin/env bash
# Cross-compiles every release target into dist/. Usage: package.sh <version>
set -euo pipefail
version=${1:?usage: package.sh <version>}
cd "$(dirname "$0")/.."
rm -rf dist
mkdir -p dist/stage

targets=(aarch64-macos x86_64-macos aarch64-linux-musl x86_64-linux-musl aarch64-windows x86_64-windows)
for target in "${targets[@]}"; do
  prefix=dist/stage/$target
  zig build -Doptimize=safe -Dtarget="$target" -Dcpu=baseline -Dversion="$version" -p "$prefix"
  name=codebale-$version-${target%-musl}
  case $target in
    *windows) (cd "$prefix/bin" && zip -q "../../../$name.zip" codebale.exe) ;;
    *) tar -czf "dist/$name.tar.gz" -C "$prefix/bin" codebale ;;
  esac
done

rm -rf dist/stage
cd dist
if command -v sha256sum >/dev/null; then sha256sum codebale-*; else shasum -a 256 codebale-*; fi > SHA256SUMS
