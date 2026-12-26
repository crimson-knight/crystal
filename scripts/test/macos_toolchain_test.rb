# frozen_string_literal: true

require "tmpdir"
require "fileutils"
require "json"
require "open3"
require "yaml"
require_relative "../macos_toolchain"

ROOT = File.expand_path("../..", __dir__)
WORKFLOW = File.join(ROOT, ".github/workflows/fork-ci.yml")
JOBS = YAML.safe_load(File.read(WORKFLOW), aliases: true).fetch("jobs")

def check(ok, label)
  raise label unless ok
end

# All three callers must use the same verified step, with the complete
# cold path, bootstrap checksum and dependency checks still in place.
steps = %w[macos-build macos macos-compiler].map do |job|
  found = JOBS.fetch(job).fetch("steps").select { |step| step.dig("env", "HOMEBREW_BOTTLE_PINS") }
  check(found.size == 1, "expected one tools step in #{job}")
  found.first
end
check(steps.uniq.size == 1, "different macOS installations")
pins = MacOSToolchain.pins(steps.first.fetch("env").fetch("HOMEBREW_BOTTLE_PINS"))
check(pins.map(&:first) == %w[lz4 xz zstd llvm@21 ca-certificates openssl@3 pkgconf], "bottle inventory")
script = steps.first.fetch("run")
decision, rest = script.split('mkdir -p "$RUNNER_TEMP/downloads"', 2)
check(decision.include?("scripts/macos_toolchain.rb") && rest, "missing tool verification")
check(rest.match?(/[0-9a-f]{64}  crystal\.tar\.gz".*shasum -a 256 -c -/), "bootstrap digest")
cold, common = rest.split("core_tap_after=", 2)
check(cold.include?('if [ "$tool_status" = 3 ]; then') &&
      cold.index('bottle_file}" | shasum -a 256 -c -') < cold.index('brew install --ignore-dependencies'), "cold install order")
check(common.include?("runtime_dependencies") && common.include?("libLLVM.dylib"), "shared verification")
check(JOBS.fetch("macos-decision").fetch("steps").any? { |s| s["run"] == "ruby scripts/test/macos_toolchain_test.rb" },
      "workflow must run these cases")
nightly = YAML.safe_load(File.read(File.join(ROOT, ".github/workflows/macos.yml")), aliases: true)
nightly_tools = nightly.fetch("jobs").fetch("llvm-21").fetch("steps").find { |s| s.dig("env", "HOMEBREW_BOTTLE_PINS") }
check(MacOSToolchain.pins(nightly_tools.fetch("env").fetch("HOMEBREW_BOTTLE_PINS")) == pins, "nightly bottle pins")

def exercise(script, env, answer, error = nil)
  out, err, status = Open3.capture3(env, "/bin/bash", "-c", script + "\necho status=$tool_status\n", unsetenv_others: true)
  if error
    check(status.exitstatus == 1 && err == "macOS tools: #{error}\n" && out.empty?,
          "expected refusal #{error.inspect}, got #{[out,err,status.exitstatus].inspect}")
  else
    check(status.success? && out.lines.last == "status=#{answer}\n" && err.empty?,
          "expected #{answer}, got #{[out,err,status.exitstatus].inspect}")
  end
end

Dir.mktmpdir do |temp|
  dir = File.realpath(temp)
  prefix = File.join(dir, "prefix")
  bottles = File.join(dir, "bottles")
  record = File.join(dir, "prepared.json")
  FileUtils.mkdir_p([bottles, "#{prefix}/bin", "#{prefix}/opt"])
  File.write("#{prefix}/bin/brew", "#!/bin/sh\nexit 88\n")
  File.chmod(0o755, "#{prefix}/bin/brew")
  hashes = {}
  %w[fast llvm@21].each do |name|
    sha = hashes[name] = Digest::SHA256.hexdigest(name)
    File.binwrite(File.join(bottles,sha),name)
    keg = "#{prefix}/Cellar/#{name}/1.2"
    FileUtils.mkdir_p(keg)
    File.symlink(keg, "#{prefix}/opt/#{name}")
    File.write("#{keg}/tool", name)
    File.symlink("tool", "#{keg}/alias")
    deps = name == "fast" ? [] : [{"full_name"=>"fast"}]
    File.write("#{keg}/INSTALL_RECEIPT.json", JSON.generate("runtime_dependencies"=>deps))
  end
  text = hashes.map { |name,sha| "#{name} 1.2_0 arm64_tahoe #{sha}" }.join("\n")
  base = {"GITHUB_WORKSPACE"=>ROOT, "RUNNER_ENVIRONMENT"=>"self-hosted",
          "PATH"=>"#{prefix}/bin:/usr/bin:/bin", "HOMEBREW_BOTTLE_PINS"=>text}
  # Run the actual install loop with two small, real checksums. The first
  # installer consumes stdin, as a tool invoked by Homebrew can do.
  fixture = <<~'SH'
    set -euo pipefail
    tool_status=3
    curl() { printf '%s' "$formula" > "$bottle_file"; }
    brew() {
      case "$1" in
        install) cat >/dev/null; echo "$formula" >> "$RUNNER_TEMP/installed" ;;
        list) grep -qx "$formula" "$RUNNER_TEMP/installed" 2>/dev/null && echo "$formula $bottle_version" ;;
        --prefix) cat >/dev/null; echo "$RUNNER_TEMP/prefix/Cellar/$2/1.2" ;;
        *) exit 9 ;;
      esac
    }
  SH
  installed = File.join(dir, "installed")
  [script, nightly_tools.fetch("run")].each do |source|
    loops = source.scan(/^[ ]*while read -r formula .*?^[ ]*done [^\n]*/m)
    check(loops.size == 2, "expected install and dependency loops")
    install = fixture + loops.first + "\n" + source[/^list_of_pinned_formulae=.*$/] + "\n" + loops.last
    run = lambda do |input|
      Open3.capture3(base.merge("RUNNER_TEMP"=>dir, "HOMEBREW_BOTTLE_PINS"=>input),
                     "/bin/bash", "-c", install, unsetenv_others: true)
    end
    out, err, ok = run.call(text)
    check(ok.success? && File.readlines(installed, chomp: true) == hashes.keys, "cold pin input: #{err}")
    check(out.scan(/^(\S+) receipt runtime dependencies:/).flatten == hashes.keys, "dependency pin input: #{out}")
    File.unlink(installed)
    _, err, bad = run.call(text.sub(hashes.fetch("fast"), "0"*64))
    check(!bad.success? && err.include?("did NOT match") && !File.exist?(installed), "bad archive: #{err}")
  end
  exercise(decision,base,3)
  raw = MacOSToolchain.record(prefix,bottles,text)
  File.binwrite(record,raw)
  env = base.merge("CRYSTAL_CI_TOOL_RECEIPT"=>record,"CRYSTAL_CI_TOOL_SHA256"=>Digest::SHA256.hexdigest(raw))
  exercise(decision,env,0)
  exercise(decision,env.merge("RUNNER_ENVIRONMENT"=>"github-hosted"),3)
  exercise(decision,env.merge("HOMEBREW_BOTTLE_PINS"=>text.sub("1.2_0","1.2_1")),3)
  exercise(decision,env.merge("HOMEBREW_BOTTLE_PINS"=>text.lines.reverse.join("\n")),3)
  exercise(decision,env.merge("PATH"=>"/usr/bin:/bin"),1,"tool receipt belongs to another prefix")
  second = "#{dir}/second"
  FileUtils.cp_r(prefix,second)
  File.write("#{second}/Cellar/llvm@21/1.2/extra","second")
  exercise(decision,env.merge("PATH"=>"#{second}/bin:/usr/bin:/bin"),1,"tool receipt belongs to another prefix")
  check(File.read("#{second}/Cellar/llvm@21/1.2/extra") == "second", "second prefix changed")
  altered = lambda do |message, context = env, &change|
    data = JSON.parse(raw)
    change.call(data)
    bytes = JSON.generate(data)
    File.binwrite(record, bytes)
    exercise(decision,context.merge("CRYSTAL_CI_TOOL_SHA256"=>Digest::SHA256.hexdigest(bytes)),1,message)
    File.binwrite(record,raw)
  end
  link = "#{dir}/alias"
  File.symlink(prefix, link)
  altered.call("tool receipt belongs to another prefix",env.merge("PATH"=>"#{link}/bin:/usr/bin:/bin")) { |r| r["prefix"] = link }
  altered.call("invalid tool receipt") { |r| r["schema"] = 2 }
  altered.call("invalid recorded pins") { |r| r["pins"][0][1] = 1 }
  altered.call("invalid macOS bottle pin") { |r| r["pins"][0][3] = "a"*63 }
  altered.call("invalid recorded pins") { |r| r["pins"][0] = [r["pins"][0].join(" ")] }
  altered.call("invalid recorded pins") { |r| r["installed"].delete("fast") }
  altered.call("invalid recorded pins") { |r| r["installed"]["other"] = "0"*64 }
  altered.call("invalid recorded pins") { |r| r["installed"]["fast"] = "0"*63 }
  exercise(decision,env,0)
  exercise(decision,env.merge("HOMEBREW_BOTTLE_PINS"=>""),1,"missing macOS bottle pins")
  exercise(decision,env.merge("HOMEBREW_BOTTLE_PINS"=>text[0...-1]),1,"invalid macOS bottle pin")
  exercise(decision,env.merge("HOMEBREW_BOTTLE_PINS"=>text+"\n"+text),1,"duplicate macOS bottle pin")
  exercise(decision,base.merge("CRYSTAL_CI_TOOL_RECEIPT"=>record),1,"incomplete tool receipt")
  exercise(decision,base.merge("CRYSTAL_CI_TOOL_SHA256"=>"a"*64),1,"incomplete tool receipt")
  File.binwrite(record,raw+" ")
  exercise(decision,env,1,"tool receipt checksum mismatch")
  File.binwrite(record,"{}")
  exercise(decision,env.merge("CRYSTAL_CI_TOOL_SHA256"=>Digest::SHA256.hexdigest("{}")),1,"invalid tool receipt")
  File.unlink(record)
  exercise(decision,env,1,"invalid tool receipt file")
  File.binwrite(record,raw)
  archive = File.join(bottles,hashes.fetch("fast"))
  File.unlink(archive)
  exercise(decision,env,1,"archive checksum mismatch for fast")
  File.binwrite(archive,"last")
  exercise(decision,env,1,"archive checksum mismatch for fast")
  File.binwrite(archive,"fast")
  keg = "#{prefix}/Cellar/llvm@21/1.2"
  [[record,"invalid tool receipt file"], [archive,"archive checksum mismatch for fast"],
   [keg,"linked installed keg for llvm@21"]].each do |source, error|
    moved = "#{dir}/moved"
    File.rename(source,moved)
    File.symlink(moved,source)
    exercise(decision,env,1,error)
    File.unlink(source)
    File.rename(moved,source)
    exercise(decision,env,0)
  end
  Dir.mkdir("#{prefix}/Cellar/llvm@21/1.3")
  exercise(decision,env,1,"wrong installed version of llvm@21")
  Dir.rmdir("#{prefix}/Cellar/llvm@21/1.3")
  opt = "#{prefix}/opt/llvm@21"
  File.unlink(opt)
  File.symlink("#{prefix}/Cellar/fast/1.2",opt)
  exercise(decision,env,1,"wrong installed version of llvm@21")
  File.unlink(opt)
  File.symlink(keg,opt)
  File.mkfifo("#{keg}/pipe")
  exercise(decision,env,1,"unexpected file type in #{keg}")
  File.unlink("#{keg}/pipe")
  File.rename("#{keg}/tool","#{keg}/tool2")
  exercise(decision,env,1,"installed content mismatch for llvm@21")
  File.rename("#{keg}/tool2","#{keg}/tool")
  exercise(decision,env,0)
  File.write("#{keg}/tool","llvm@22")
  exercise(decision,env,1,"installed content mismatch for llvm@21")
  File.write("#{keg}/tool","llvm@21")
  mode = File.stat("#{keg}/tool").mode & 0o777
  File.chmod(mode ^ 0o100,"#{keg}/tool")
  exercise(decision,env,1,"installed content mismatch for llvm@21")
  File.chmod(mode,"#{keg}/tool")
  File.unlink("#{keg}/alias")
  File.symlink("other","#{keg}/alias")
  exercise(decision,env,1,"installed content mismatch for llvm@21")
  File.unlink("#{keg}/alias")
  File.symlink("tool","#{keg}/alias")
  receipt = "#{keg}/INSTALL_RECEIPT.json"
  saved = File.read(receipt)
  File.unlink(receipt)
  exercise(decision,env,1,"invalid installation receipt for llvm@21")
  ["{", "{}", "[]"].each do |input|
    File.write(receipt,input)
    exercise(decision,env,1,"invalid installation receipt for llvm@21")
  end
  File.write(receipt,'{"runtime_dependencies":null}')
  exercise(decision,env,1,"unpinned runtime dependency of llvm@21")
  File.write(receipt,saved.sub("fast","other"))
  exercise(decision,env,1,"unpinned runtime dependency of llvm@21")
  File.write(receipt,saved)
  File.rename(keg,keg+".old")
  exercise(decision,env,1,"wrong installed version of llvm@21")
  File.rename(keg+".old",keg)
  exercise(decision,env,0)
end
puts "Prepared macOS toolchain, cold install and all three workflow callers passed"
