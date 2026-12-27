#!/usr/bin/env bash
set -euo pipefail
scripts=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=scripts/test/release_helpers.sh
source "$scripts/test/release_helpers.sh"
check=$scripts/check_release_archives.sh
usage_cases "$check" DIRECTORY
cd "$RELEASE_TMP"
mkdir assets
expect 1 'invalid directory missing' "$check" missing
touch regular
expect 1 'invalid directory regular' "$check" regular
cd assets
accept() { expect 0 '' "$check" .; }
refuse() { expect 1 "$1" "$check" .; }
for system in darwin-arm64 linux-x86_64 linux-arm64; do
  printf x > "crystal-alpha-$system.tar.gz"
done
shasum -a 256 *.tar.gz > ../full
cp ../full SHA256SUMS
accept
for file in *; do
  mv "$file" ../saved
  refuse "missing or empty $file"
  mkdir "$file"
  refuse "missing or empty $file"
  rmdir "$file"
  ln -s ../saved "$file"
  refuse "missing or empty $file"
  rm "$file"
  : > "$file"
  refuse "missing or empty $file"
  mv ../saved "$file"
  accept
done
for file in *.tar.gz; do
  mv "$file" ../saved
  # The previous wildcard command succeeds on an incomplete roster.
  shasum -a 256 *.tar.gz > SHA256SUMS
  refuse "missing or empty $file"
  mv ../saved "$file"
  refuse "checksum mismatch $file"
  cp ../full SHA256SUMS
  printf y > "$file"
  refuse "checksum mismatch $file"
  printf x > "$file"
  # A truncated or extended digest must fail even with the right name.
  for suffix in short long field; do
    awk -v file="$file" -v fault="$suffix" '
      $2 != file { print; next }
      fault == "short" { print substr($1, 2) "  " file }
      fault == "long" { print $1 "0  " file }
      fault == "field" { print $0 " extra" }
    ' ../full > SHA256SUMS
    refuse "checksum mismatch $file"
  done
  cp ../full SHA256SUMS
  shasum -a 256 "$file" >> SHA256SUMS
  refuse "checksum mismatch $file"
  cp ../full SHA256SUMS
  accept
done
for file in extra.tar.gz extra .hidden 'extra file'; do
  printf x > "$file"
  refuse "unexpected file $file"
  shasum -a 256 "$file" >> SHA256SUMS
  refuse "unexpected file $file"
  cp ../full SHA256SUMS
  rm "$file"
  accept
done
check_extra_lines() {
  local sums=$1
  cp "$sums" ../original
  for extra in 'bad  extra.tar.gz' garbage ''; do
    printf '%s\n' "$extra" >> "$sums"
    name=${extra##* }
    refuse "unexpected checksum ${name:-<empty>}"
    cp ../original "$sums"
    accept
  done
}
check_extra_lines SHA256SUMS
printf xx > "crystal-alpha-darwin-arm64.tar.gz"
shasum -a 256 *.tar.gz | sort -r > SHA256SUMS
accept
report "Release archives"
