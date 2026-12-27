#!/usr/bin/env bash
# Exercise the read-only release steps using the workflow itself.
set -euo pipefail
scripts=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=scripts/test/release_helpers.sh
source "$scripts/test/release_helpers.sh"
root=$(cd "$scripts/.." && pwd)
cd "$RELEASE_TMP"
ruby -ryaml - "$root/.github/workflows/release.yml" <<'RUBY'
jobs = YAML.safe_load(File.read(ARGV.first), aliases: true).fetch("jobs")
def step(jobs, job, name)
  jobs.fetch(job).fetch("steps").find { |s| s["name"] == name }.fetch("run")
end
verify = "Check every native archive before publication"
raise "rehearsal and tag checks differ" unless step(jobs, "release", verify) == step(jobs, "rehearsal", verify)
File.write("verify", step(jobs, "release", verify))
File.write("existing", step(jobs, "macos-gate", "Skip native builds for an existing release"))
File.write("source", step(jobs, "release", "Build source tarball"))
RUBY
export PATH="$RELEASE_TMP:$PATH" GITHUB_OUTPUT=$PWD/output GITHUB_ENV=$PWD/environment
export GIT_DIR="$root/.git" GIT_WORK_TREE="$RELEASE_TMP"
export TAG=v1.0.0-incremental-1 GITHUB_REPOSITORY=fixture/tool
printf '#!/bin/sh\nexit "$STATUS"\n' > gh
chmod +x gh
for STATUS in 0 1; do
  export STATUS
  : > output
  expect 0 '' bash -e existing
  if [[ $STATUS == 0 ]]; then
    expect 0 published=true cat output
  else
    expect 0 published=false cat output
  fi
done
mkdir dist
ln -s "$scripts" scripts
for target in darwin-arm64 linux-arm64 linux-x86_64; do
  printf x > "dist/crystal-alpha-$target.tar.gz"
done
expect 0 '' bash -eo pipefail verify
touch dist/extra
expect 1 'unexpected file extra' bash -eo pipefail verify
commit=$(git rev-parse HEAD)
export SHA
for SHA in '' "${commit%?}" "${commit}0" "x${commit#?}"; do
  expect 1 'checkout does not match SHA' bash -e source
done
SHA=$commit
expect 0 '' bash -e source
expect 0 "VERSION=${TAG#v}" cat environment
[[ -s crystal-alpha-${TAG#v}.tar.gz ]] || { echo 'missing source archive'; exit 1; }
report "Release workflow"
