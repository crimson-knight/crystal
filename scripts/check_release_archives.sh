#!/usr/bin/env bash
set -euo pipefail
cd "$1"
for system in darwin-arm64 linux-x86_64 linux-arm64; do
  file="crystal-alpha-$system.tar.gz"
  if [[ ! -s $file ]]; then echo "missing or empty $file" >&2; exit 1; fi
  actual=$(shasum -a 256 "$file")
  if [[ ! -f SHA256SUMS ]] || ! awk -v expected="$actual" -v file="$file" '
    $2 == file { count++; if ($0 == expected) valid++ }
    END { exit !(count == 1 && valid == 1) }
  ' SHA256SUMS; then
    echo "checksum mismatch $file" >&2
    exit 1
  fi
done
