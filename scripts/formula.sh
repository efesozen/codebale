#!/usr/bin/env bash
# Prints the Homebrew formula. Usage: formula.sh <version> <owner/repo> <SHA256SUMS>
set -euo pipefail
version=${1:?version} repo=${2:?owner/repo} sums=${3:?SHA256SUMS file}

sha() {
  local value
  value=$(awk -v f="codebale-$version-$1.tar.gz" '$2 == f { print $1 }' "$sums")
  [[ -n $value ]] || { echo "no checksum for $1" >&2; return 1; }
  printf '%s' "$value"
}

# Assigned first so that a missing checksum stops the script.
mac_arm=$(sha aarch64-macos)
mac_intel=$(sha x86_64-macos)
linux_arm=$(sha aarch64-linux)
linux_intel=$(sha x86_64-linux)
base=https://github.com/$repo/releases/download/v$version

cat <<RUBY
class Codebale < Formula
  desc "Pack a codebase into one prompt-ready file"
  homepage "https://github.com/$repo"
  version "$version"

  on_macos do
    on_arm do
      url "$base/codebale-$version-aarch64-macos.tar.gz"
      sha256 "$mac_arm"
    end
    on_intel do
      url "$base/codebale-$version-x86_64-macos.tar.gz"
      sha256 "$mac_intel"
    end
  end

  on_linux do
    on_arm do
      url "$base/codebale-$version-aarch64-linux.tar.gz"
      sha256 "$linux_arm"
    end
    on_intel do
      url "$base/codebale-$version-x86_64-linux.tar.gz"
      sha256 "$linux_intel"
    end
  end

  def install
    bin.install "codebale"
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/codebale --version")
  end
end
RUBY
