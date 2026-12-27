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
case $target in
  linux-arm64) hash=c866cf7fe16c1974c03281b0b5f1b4484d994f742da56fcf2e34ad2e35bfe384 ;;
  linux-x86_64) hash=4bdaa7af446919467f7492ec2f4577feea3828996bee86f883cc7225eaa8fc84 ;;
  darwin-arm64) hash=32df793141842d5d179eb2e337a55add009f2bdfbbb3d0219a38b7383763e850 ;;
esac
curl -fsSL --retry 3 "https://github.com/amberframework/amber_cli/releases/download/v2.0.33/amber_cli-$target.tar.gz" -o app.tgz
echo "$hash  app.tgz" | shasum -a 256 -c -
tar xzf app.tgz
./amber new native_probe --no-deps --skip-agent-setup -y
cd native_probe
while read -r name repo ref tree; do
  git init -q "lib/$name"
  git -C "lib/$name" fetch -q --depth=1 "https://github.com/$repo.git" "$ref"
  test "$(git -C "lib/$name" rev-parse 'FETCH_HEAD^{tree}')" = "$tree"
  git -C "lib/$name" checkout -q --detach FETCH_HEAD
done <<'PINS'
amber amberframework/amber 0ebea9c8314bcfc6a166840e43715888d6c68099 4054ca7fc5025fc575a03435f325f1eff6c89110
grant crimson-knight/grant 5e6e3dbd77194c699ac4da30b0fc57a4cb7dba4b c2ec349f37a0cdb6bf83f4f5a3aabeb335c5a532
asset_pipeline amberframework/asset_pipeline 8cf6749bfc6df133d0fcc646a37216141e97906d 54a57793cb3724e0a3ce2973a28251ccdd824582
db crystal-lang/crystal-db refs/tags/v0.15.0 947ce919a48fc8faa01d10a6e1fadfffd6dde369
mica amberframework/mica refs/tags/v0.10.6 22bacb5f899d9ba095c6fdd5f0a56bec6594ba7c
beryl amberframework/beryl refs/tags/v0.2.10 95187b723dab7cd67823a5ddb38dd6919933370c
PINS
"${measure[@]}" crystal-alpha spec -Dwithout_mt
