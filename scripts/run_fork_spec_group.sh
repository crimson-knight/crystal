#!/usr/bin/env bash
# Compile the complete group in definition order on every platform. Release
# slices share a definition order. Incremental workers share one binary.
set -euo pipefail

unset SPEC_SPLIT SPEC_GROUP_ALL_EXAMPLES
case "${RUNNER_OS:-}" in
  Linux|macOS) ;;
  *) echo "::error::unknown runner OS '${RUNNER_OS:-}'"; exit 1 ;;
esac
case "${PART:-}" in
  incremental) patterns="${INCREMENTAL_SPEC_GROUP:?}" ;;
  release-0of2|release-1of2) patterns="${RELEASE_SPEC_GROUP:?}" ;;
  *) echo "::error::unknown spec group '${PART:-}'"; exit 1 ;;
esac

# Expand each pattern separately so a missing required file fails the job.
read -r -a list_of_patterns <<< "$patterns"
shopt -s nullglob
list_of_spec_files=()
for pattern in "${list_of_patterns[@]}"; do
  matches=()
  # shellcheck disable=SC2086 # Expand globs, including optional files.
  for file in $pattern; do
    if [ -f "$file" ]; then matches+=("$file"); fi
  done
  if [ "${#matches[@]}" = 0 ]; then
    case " $SPEC_FILES_THAT_MAY_BE_ABSENT " in
      *" $pattern "*) echo "::notice::$pattern is not on this branch"; continue ;;
    esac
    echo "::error::no spec file matches $pattern: the group in fork-ci.yml names a file that was renamed or deleted"
    exit 1
  fi
  for file in "${matches[@]}"; do
    case " $FORK_SPEC_EXCLUDED " in *" $file "*) continue ;; esac
    list_of_spec_files+=("$file")
  done
done
if [ "${#list_of_spec_files[@]}" = 0 ]; then
  echo "::error::empty spec group $PART"
  exit 1
fi
printf 'spec file: %s\n' "${list_of_spec_files[@]}"

# The Linux wrapper runs one command in /mnt with a fresh environment.
# Set SPEC_SPLIT inside that command, keeping the unsplit list independent.
run_in_checkout() {
  if [ "$RUNNER_OS" = Linux ]; then
    local command
    printf -v command '%q ' "$@"
    "$RUNNER_TEMP/in-image" "$command < /dev/null"
  else
    "$@" < /dev/null
  fi
}

read -r -a flags <<< "${FORK_SPEC_FLAGS:?}"
if [[ "$PART" = incremental && "$RUNNER_OS" = Linux ]]; then
  if [[ -z ${RUNNER_TEMP:-} || ! -f $RUNNER_TEMP/in-image || ! -x $RUNNER_TEMP/in-image ]]; then
    echo "::error::Linux incremental needs the image wrapper"
    exit 1
  fi
  # Linux checks every file except its own declared platform exclusions.
  export SPEC_FILES_SKIPPED_HERE="${INCREMENTAL_SPEC_FILES_SKIPPED_ON_LINUX:-}"
  unset SPEC_EXAMPLES_ALLOWED_PENDING
fi
run_in_checkout bin/crystal build "${flags[@]}" -o .build/fork_spec "${list_of_spec_files[@]}"
if [ "$RUNNER_OS" = macOS ]; then
  # Specs that call .build/crystal directly need the checkout's standard library.
  export CRYSTAL_PATH="lib:$PWD/src"
fi

listed=.build/fork_spec_listed.xml
report=.build/fork_spec_report.xml
if [ "$PART" = incremental ]; then
  # Bound nested compilers in the file groups after the single group build.
  export CRYSTAL_WORKERS=2
  exec python3 -I -B scripts/run_fork_incremental.py "${list_of_spec_files[@]}"
else
  slice="${PART#release-}"
  split="${slice%of*}%${slice#*of}"
  echo "SPEC_SPLIT=$split"
  mkdir -p .ci/spec-coverage
  if [ "$RUNNER_OS" = Linux ]; then
    echo /mnt > .ci/spec-coverage/checkout-root
  else
    pwd -P > .ci/spec-coverage/checkout-root
  fi
  all=.ci/spec-coverage/all-examples.xml
  report=.ci/spec-coverage/examples-run.xml
  run_in_checkout .build/fork_spec --dry-run --order=default --junit_output "$all" > /dev/null
  run_in_checkout env SPEC_SPLIT="$split" .build/fork_spec --dry-run --order=default --junit_output "$listed" > /dev/null
  run_in_checkout env SPEC_SPLIT="$split" .build/fork_spec --verbose --order=default --junit_output "$report"
  export SPEC_GROUP_ALL_EXAMPLES="$all"
fi

# A run can stop registering files early and still return success.
scripts/check_spec_group_files_ran.sh "$listed" "$report" "${list_of_spec_files[@]}"
