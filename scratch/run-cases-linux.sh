#!/bin/bash
# Discovery round, crimson-knight/crystal #442: builds the baseline compiler
# from the exported commit on the Mac Studio (toolchain inputs checked by
# SHA-256 first), then runs every case in cases/ through build --no-codegen,
# run (for cases that print), tool bounds-specs -o and --openapi, docs, and
# crystal spec on a written spec. OUT01-OUT03 get their own output folders.
set -euo pipefail
root="$PWD"
mkdir -p .build/tmp
export TMPDIR="$root/.build/tmp"
mkdir -p wrap
cat > wrap/crystal <<EOF
#!/bin/bash
export CRYSTAL_PATH="$root/lib:$root/src" CRYSTAL_CACHE_DIR="$root/.build/cache" CRYSTAL_HAS_WRAPPER=1
exec "$root/.build/crystal" "\$@"
EOF
chmod +x wrap/crystal
export CRYSTAL_SPEC_COMPILER_BIN="$root/wrap/crystal"
wrap/crystal --version | head -1
echo "BUILD OK"

export root
first() { grep -m1 -E 'Error|bug in the Crystal|OverflowError|Arithmetic|^[{(]|examples?, ' "$1" 2>/dev/null | cut -c1-300 || true; }
export -f first
lim() { perl -e 'alarm shift @ARGV; exec @ARGV' "$@"; }
export -f lim

run_one() { # ID
  local id=$1 W="$root/wrap/crystal" L="$root/logs/$1" b r t o s d
  mkdir -p "$L/out"
  cd "$root/cases"
  lim 180 "$W" build --no-codegen --no-color "$id.cr" -o /dev/null >"$L/build.log" 2>&1; b=$?
  r=-
  if [ $b -eq 0 ]; then lim 300 "$W" run --no-color "$id.cr" >"$L/run.log" 2>&1; r=$?; fi
  lim 180 "$W" tool bounds-specs "$id.cr" -o "$L/out/${id}_spec.cr" >"$L/tool.log" 2>&1; t=$?
  lim 180 "$W" tool bounds-specs "$id.cr" --openapi "$L/out/$id.json" >"$L/openapi.log" 2>&1; o=$?
  s=-
  if [ -f "$L/out/${id}_spec.cr" ]; then
    cp "$id.cr" "$L/out/$id.cr"
    lim 600 "$W" spec "$L/out/${id}_spec.cr" --no-color >"$L/spec.log" 2>&1; s=$?
  fi
  lim 180 "$W" docs --project-name=P --project-version=1 -o "$L/docs" "$id.cr" >"$L/docs.log" 2>&1; d=$?
  local keys raises
  keys="$( [ -f "$L/out/$id.json" ] && grep -oE '"[A-Za-z:]*[#.][a-z_?!]+"' "$L/out/$id.json" | sort -u | tr '\n' ' ' )"
  raises="$( [ -d "$L/docs" ] && grep -rhoE 'raises [^<]{0,80}' "$L/docs" | sort -u | tr '\n' ';' | cut -c1-300 )"
  printf 'RESULT|%s|build=%s|run=%s|tool=%s|openapi=%s|spec=%s|docs=%s|wrote=%s%s|B:%s|R:%s|T:%s|O:%s|S:%s|D:%s|K:%s|H:%s\n' "$id" "$b" "$r" "$t" "$o" "$s" "$d" \
    "$( [ -f "$L/out/${id}_spec.cr" ] && echo spec)" "$( [ -f "$L/out/$id.json" ] && echo +json)" \
    "$(first "$L/build.log")" "$( [ "$r" = - ] && echo - || tr '\n' ' ' < "$L/run.log" | cut -c1-200)" \
    "$(first "$L/tool.log")" "$(first "$L/openapi.log")" "$( [ "$s" = - ] && echo - || first "$L/spec.log")" "$(first "$L/docs.log")" \
    "${keys:--}" "${raises:--}"
}
export -f run_one
mkdir -p logs
start=$(date +%s)
(cd cases && ls *.cr | sed 's/\.cr$//' | LC_ALL=C sort) > case-list.txt
echo "cases: $(wc -l < case-list.txt)"
xargs -P $(nproc) -I{} bash -c 'run_one "$1"' _ {} < case-list.txt > results.txt 2> run-errors.txt || true

# The rest reports each command's exit status instead of stopping on it.
set +e
echo "== output names (OUT01, OUT02)"
for n in 255 256; do
  dir="$root/names-$n"; mkdir -p "$dir"
  name="$(printf 'a%.0s' $(seq 1 $((n - 8))))_spec.cr"
  wrap/crystal tool bounds-specs cases/OUT01.cr -o "$dir/$name" > "logs/name-$n.log" 2>&1; rc=$?
  echo "RESULT|name$n|tool=$rc|entries=$(ls -A "$dir" | wc -l | tr -d ' ')|bytes=${#name}|T:$(first logs/name-$n.log)"
done >> results.txt

echo "== no hard links (OUT03)"
img="$root/.build/fat.dmg"
if hdiutil create -size 16m -fs MS-DOS -volname B442FAT "$img" >logs/fat-create.log 2>&1 \
   && mnt="$(hdiutil attach -nobrowse "$img" 2>logs/fat-attach.log | awk '/\/Volumes\//{print $NF}' | tail -1)" && [ -n "$mnt" ]; then
  wrap/crystal tool bounds-specs cases/OUT03.cr -o "$mnt/ok_spec.cr" > logs/fat.log 2>&1; rc=$?
  echo "RESULT|fat|tool=$rc|entries=$(ls -A "$mnt" | grep -v '^\.' | wc -l | tr -d ' ')|T:$(first logs/fat.log)" >> results.txt
  hdiutil detach "$mnt" >/dev/null 2>&1 || true
else
  echo "RESULT|fat|unavailable|$(cat logs/fat-create.log logs/fat-attach.log 2>/dev/null | tr '\n' ' ' | cut -c1-200)" >> results.txt
fi

echo "case run took $(( $(date +%s) - start )) s; results: $(grep -c '^RESULT' results.txt)"
cat results.txt
tar czf logs.tgz logs case-list.txt run-errors.txt results.txt
ls -l results.txt logs.tgz
echo "JOB DONE"
