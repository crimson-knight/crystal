#!/usr/bin/env bash
set -euo pipefail
check="$(cd "$(dirname "$0")/.." && pwd)/check_release_archives.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
refuse() {
  code=0
  result=$("$check" . 2>&1) || code=$?
  [[ $code = 1 && $result = "$1" ]] || { echo "expected $1, got $code $result"; exit 1; }
}
for system in darwin-arm64 linux-x86_64 linux-arm64; do
  printf x > "crystal-alpha-$system.tar.gz"
done
shasum -a 256 *.tar.gz > full
cp full SHA256SUMS
"$check" .
for file in *.tar.gz; do
  mv "$file" saved
  shasum -a 256 *.tar.gz > SHA256SUMS
  refuse "missing or empty $file"
  : > "$file"
  refuse "missing or empty $file"
  mv saved "$file"
  refuse "checksum mismatch $file"
  cp full SHA256SUMS
  printf y > "$file"
  refuse "checksum mismatch $file"
  printf x > "$file"
  shasum -a 256 "$file" >> SHA256SUMS
  refuse "checksum mismatch $file"
  cp full SHA256SUMS
  "$check" .
done
rm SHA256SUMS
refuse 'checksum mismatch crystal-alpha-darwin-arm64.tar.gz'
echo 'Three targets restored. All 16 refusals matched.'
