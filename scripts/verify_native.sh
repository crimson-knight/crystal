#!/usr/bin/env bash
set -euxo pipefail
target=$1
uname -a
mkdir clean
tar xzf "dist/crystal-alpha-$target.tar.gz" -C clean
if [[ $target = linux-arm64 ]]; then tar xzf dist/minecart-linux-arm64.tar.gz -C clean/bin; fi
root=$PWD/clean
mkdir "$root/home"
export HOME=$root/home CRYSTAL_CACHE_DIR=$root/cache
export PATH=$root/bin:/usr/bin:/bin:/usr/sbin:/sbin
export CRYSTAL=$root/bin/crystal-alpha
if [[ $target = darwin-arm64 ]]; then measure=(/usr/bin/time -l); else measure=(/usr/bin/time -v); fi
cd clean
crystal-alpha --version
crystal-alpha env
if [[ $target = linux-arm64 ]]; then
  "${measure[@]}" minecart --version
  shards-alpha --version
fi
echo 'puts 6 * 7' >hello.cr
"${measure[@]}" crystal-alpha build hello.cr
test "$(./hello)" = 42
curl -fsSL --retry 3 https://codeload.github.com/amberframework/amber/tar.gz/f2ca77602cabe75a0309c3ccb1d6aacffdb47f74 -o app.tgz
echo '91f5a38871c096f1bace0e8ec1f9fd6f23ce0278adfbb88cae8fd85ff6e09454  app.tgz' | shasum -a 256 -c -
tar xzf app.tgz
cd amber-*/examples/zero_link_app
ruby -ryaml -e '
YAML.safe_load(File.read("shard.lock")).fetch("shards").each do |name, item|
  dest = "lib/#{name}"
  version = item.fetch("version")
  ref = version.include?("+git.commit.") ? version.split(".").last : "refs/tags/v#{version}"
  system("git", "init", "-q", dest) or abort
  system("git", "-C", dest, "fetch", "-q", "--depth=1", item.fetch("git"), ref) or abort
  abort name unless "git-tree:" + `git -C #{dest} rev-parse FETCH_HEAD^{tree}`.strip == item.fetch("checksum")
  system("git", "-C", dest, "checkout", "-q", "--detach", "FETCH_HEAD") or abort
end'
"${measure[@]}" crystal-alpha spec -Dwithout_mt
