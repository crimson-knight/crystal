#!/usr/bin/env bash
# Check how the workflow selects files and passes the split to the binary.
set -euo pipefail
scripts="$(cd "$(dirname "$0")/.." && pwd)"
# Resolve the timeout from the workflow, including the shared Mac steps.
ruby -ryaml - "$scripts/../.github/workflows/fork-ci.yml" <<'RUBY'
jobs = YAML.safe_load(File.read(ARGV.fetch(0)), aliases: true).fetch("jobs")
group = lambda do |name|
  steps = jobs.fetch(name).fetch("steps").select { |s| s["run"] == "scripts/run_fork_spec_group.sh" }
  abort "expected one compiler group in #{name}" unless steps.size == 1
  steps.first
end
mac = group.call("macos")
%w[macos macos-build macos-compiler].each do |name|
  abort "#{name} job must keep 100 minutes" unless jobs.fetch(name)["timeout-minutes"] == 100
end
abort "Linux group must keep 45 minutes" unless group.call("linux")["timeout-minutes"] == 45
linux = jobs.fetch("linux")
abort "one incremental job per selected Linux architecture" unless linux.dig("strategy", "matrix", "part").count("incremental") == 1
wrapper = linux.fetch("steps").find { |step| step["name"] == "Prepare the build image" }
abort "Linux workers need the mounted checkout" unless wrapper && wrapper["run"].include?('-v "$GITHUB_WORKSPACE":/mnt -w /mnt')
abort "different Mac group steps" unless group.call("macos-compiler") == mac
abort "unexpected Mac group selection" unless mac["if"] == "startsWith(matrix.part, 'release-') || matrix.part == 'incremental'"
rule = mac["timeout-minutes"].to_s.match(/\A\$\{\{ matrix\.part == '([^']+)' && (\d+) \|\| (\d+) \}\}\z/)
abort "expected a Mac group timeout by part" unless rule
parts = %w[macos macos-compiler].flat_map { |name| jobs[name].dig("strategy", "matrix", "part") }
abort "missing Mac incremental part" unless jobs["macos"].dig("strategy", "matrix", "part").include?("incremental")
(parts + ["incremental-next", "", nil]).each do |part|
  limit = Integer(part == rule[1] ? rule[2] : rule[3], 10)
  expected = part == "incremental" ? 80 : 50
  abort "expected #{expected} minutes for #{part.inspect}, got #{limit}" unless limit == expected
end
puts "ok   Mac incremental 80, other parts 50, job 100, Linux group 45"
RUBY
fixture="$(mktemp -d "${TMPDIR:-/tmp}/fork-group.XXXXXX")"
trap 'rm -rf "$fixture"' EXIT
cd "$fixture"
mkdir -p bin .build .ci spec
ln -s "$scripts" scripts
touch spec/a_spec.cr spec/b_spec.cr spec/excluded_spec.cr
export RUNNER_TEMP="$fixture" FORK_SPEC_FLAGS='-D strict_multi_assign'
export INCREMENTAL_SPEC_GROUP='spec/*_spec.cr spec/optional.cr'
export RELEASE_SPEC_GROUP='spec/a_spec.cr spec/b_spec.cr'
export SPEC_FILES_THAT_MAY_BE_ABSENT='spec/optional.cr' FORK_SPEC_EXCLUDED='spec/excluded_spec.cr'
export SPEC_FILES_SKIPPED_HERE='' SPEC_EXAMPLES_ALLOWED_PENDING=''

# Match the clean environment and single command string of the Linux image.
cat > in-image <<'SH'
#!/bin/sh
command=$(printf '%s' "$1" | sed 's|/mnt/|./|g')
exec env -i PATH="$PATH" /bin/sh -c "$command"
SH
cat > bin/crystal <<'SH'
#!/bin/sh
test "$*" = 'build -D strict_multi_assign -o .build/fork_spec spec/a_spec.cr spec/b_spec.cr' || exit 1
touch built
SH
cat > .build/fork_spec <<'SH'
#!/bin/sh
set -eu
echo "$1 ${SPEC_SPLIT:-all}" >> calls
while [ "$1" != --junit_output ]; do shift; done
{
  count=1
  if [ "${SPEC_SPLIT:-all}" = all ]; then count=2; fi
  echo "<testsuite tests=\"$count\" errors=\"0\" failures=\"0\" skipped=\"0\">"
  for file in a b; do
    case "${SPEC_SPLIT:-all}-$file" in 0%2-b|1%2-a) continue ;; esac
    echo "  <testcase file=\"spec/${file}_spec.cr\" classname=\"group\" name=\"$file\" line=\"1\"/>"
  done
  echo '</testsuite>'
} > "$2"
SH
chmod +x in-image bin/crystal .build/fork_spec

expect_refusal() {
  if PART="$1" RUNNER_OS=Linux scripts/run_fork_spec_group.sh >log 2>&1 || [ -e built ] || ! grep -Fq "$2" log; then
    echo "FAIL expected refusal for '$1'"
    cat log
    exit 1
  fi
  echo "ok   refused '$1' before the build ($2)"
}
expect_refusal '' 'unknown spec group'
expect_refusal release-2of2 'unknown spec group'
RELEASE_SPEC_GROUP=spec/missing.cr expect_refusal release-0of2 'no spec file matches'
RUNNER_TEMP='' expect_refusal incremental 'Linux incremental needs the image wrapper'
(unset RUNNER_TEMP; expect_refusal incremental 'Linux incremental needs the image wrapper')
RUNNER_TEMP="$fixture/absent" expect_refusal incremental 'Linux incremental needs the image wrapper'
chmod -x in-image
expect_refusal incremental 'Linux incremental needs the image wrapper'
chmod +x in-image
for os in Linux macOS; do
  for index in 0 1; do
    : > calls
    PART="release-${index}of2" RUNNER_OS="$os" scripts/run_fork_spec_group.sh
    printf '%s\n' '--dry-run all' "--dry-run $index%2" "--verbose $index%2" | diff -u - calls
    echo "ok   $os release slice $index"
  done
  : > calls
  PART=incremental RUNNER_OS="$os" scripts/run_fork_spec_group.sh
  printf '%s\n' '--dry-run all' '--verbose all' | diff -u - calls
  echo "ok   $os incremental group"
done

ruby --disable-gems "$scripts/test/fork_incremental_test.rb"
python3 -I -B "$scripts/test/fork_incremental_states_test.py"
