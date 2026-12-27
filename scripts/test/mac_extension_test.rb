# frozen_string_literal: true

require "fileutils"
require "tmpdir"
require "yaml"
require_relative "../mac_extension"

def check(value, rule)
  raise rule unless value
end

def refuse(reason)
  yield
  raise "accepted #{reason}"
rescue MacExtension::Invalid => error
  check(error.message == reason, "expected #{reason}, got #{error.message}")
end

ROOT = File.expand_path("../..", __dir__)
JOBS = YAML.safe_load(File.read("#{ROOT}/.github/workflows/fork-ci.yml"), aliases: true).fetch("jobs")
BUILD = JOBS.fetch("macos-build")
steps = BUILD.fetch("steps")
prepare = steps.find { |s| s["id"] == "extension" }
publish = steps.find { |s| s["id"] == "digest" }
upload = steps.find { |s| s.dig("with", "name") == "compiler-macos-arm64" }
check(prepare && prepare.fetch("run").include?("scripts/mac_extension.rb prepare\nmake crystal stats=1\n"),
      "prepare the compiler prerequisite first")
check(steps.index(prepare) < steps.index(publish) && steps.index(publish) < steps.index(upload) &&
      steps[steps.index(prepare)...steps.index(publish)].any? { |s| s["run"].to_s.include?("codesign --verify .build/crystal") },
      "publish after the signed release build")
check(publish.dig("env", "BUILT_EXTENSION") == '${{ steps.extension.outputs.built }}' &&
      publish.fetch("run").include?('EXPECTED_SHA256="${digest%% *}" /usr/bin/ruby --disable-gems scripts/mac_extension.rb publish') &&
      BUILD.dig("outputs", "extension") == '${{ steps.digest.outputs.extension }}', "independent producer outputs")
check(upload.dig("with", "path").lines.map(&:strip) == %w[.build/crystal .build/llvm_ext.o] &&
      upload.dig("with", "include-hidden-files"), "one compiler artifact")
check(JOBS.fetch("macos-decision").fetch("steps").any? { |s| s["run"] == "ruby scripts/test/mac_extension_test.rb" },
      "proof runs in CI")
check(JOBS.fetch("linux").fetch("steps").none? { |s| s.to_s.include?("mac_extension") }, "Linux keeps its own recipe")
%w[macos macos-compiler].each do |name|
  parts = JOBS.fetch(name).fetch("steps")
  tools = parts.find { |s| s.dig("env", "HOMEBREW_BOTTLE_PINS") }
  check(tools && tools.fetch("run").include?('LLVM_BOTTLE_SHA256=$(awk') &&
        tools.fetch("run").include?('$1 == "llvm@21" {print $4}'), "verified LLVM pin in #{name}")
  download = parts.find { |s| s.dig("with", "name") == "compiler-macos-arm64" }
  verify = parts.fetch(parts.index(download) + 1)
  check(download.dig("with", "path") == ".ci/compiler" &&
        verify.dig("env", "EXPECTED_SHA256") == '${{ needs.macos-build.outputs.sha256 }}' &&
        verify.dig("env", "EXPECTED_EXTENSION") == '${{ needs.macos-build.outputs.extension }}', "#{name} download")
  check(verify.fetch("run").lines.map(&:strip) == [
    "/usr/bin/ruby --disable-gems scripts/mac_extension.rb restore",
    "scripts/install_fork_compiler.sh", "make -q .build/crystal",
    'echo "$EXPECTED_SHA256  .build/crystal" | shasum -a 256 -c -', "bin/crystal --version"
  ], "#{name} install, freshness, bytes and version")
end

# Finite decision table. Include present-but-empty, partial, malformed,
# missing and mismatching evidence independently of local compatibility.
A = "a" * 64
B = "b" * 64
C = "c" * 64
example = "#{A}:#{B}"
invalid = ["", "f" * 63, "a" * 65, "z" + "a" * 63, "A" * 64, A + "\n"]
pairs = ["", example, "#{C}:#{B}", "#{A}:#{C}", "#{A}:#{B}:#{C}"]
invalid.each { |x| pairs.concat(["#{A}:#{x}", "#{x}:#{B}"]) }
seen = {}
cases = pairs.product([nil, false, B, C], [nil, A, C])
cases.each do |pair, bytes, key|
  expected = if pair.empty? && bytes.nil?
               :build
             elsif !["#{A}:#{B}", "#{C}:#{B}", "#{A}:#{C}"].include?(pair)
               "invalid receipt"
             elsif !bytes
               "invalid object"
             elsif pair[-64,64] != bytes
               "SHA-256 mismatch"
             elsif pair[0,64] == key
               :reuse
             else
               :build
             end
  rule = MacExtension::RULES.find { |_,_,test| test.call(pair, bytes, key) }.first
  seen[rule] = true
  check(MacExtension.decision(pair, bytes, key) == expected, "rule #{rule} for #{[pair,bytes,key].inspect}")
end
check(seen.size == MacExtension::RULES.size, "each rule decides a case")
puts "PASS #{cases.size} evidence combinations, #{seen.size} rules"

# A header has a path, a file name and contents. Distinct bits keep edits
# independently reversible, including returns to the exact starting inputs.
def edits(items)
  unused = [0,1,2,3] - items.map { |id| id & 3 }
  unused.each { |id| (0..items.size).each { |i| yield :add, items.dup.insert(i,id) } }
  items.each_index do |i|
    rest = items.dup
    item = rest.delete_at(i)
    yield :remove, rest
    yield :replace, rest.dup.insert(i,item ^ 16)
    yield :rename, rest.dup.insert(i,item ^ 4)
    yield :move, rest.dup.insert(i,item ^ 8)
    unused.each { |id| yield :replace, rest.dup.insert(i,id) }
  end
  items.permutation { |list| yield :reorder, list if items != list }
end

headers = (0...32).map { |id| [id & 8, id & 3, id & 4, id & 16] }
keys = {}
key_for = ->(ids) { keys[ids] ||= MacExtension.identity(MacExtension.digest(headers.values_at(*ids)), A) }
starts = (0..4).flat_map { |n| [0,1,2,3].permutation(n).to_a }
singles, orders = Hash.new(0), Hash.new(0)
starts.each do |before|
  saved = "#{key_for.call(before)}:#{B}"
  verify = lambda do |current, label|
    answer = MacExtension.decision(saved, B, key_for.call(current))
    check(answer == (before == current ? :reuse : :build), "fresh comparison after #{label}")
  end
  verify.call(before, :start)
  edits(before) do |first, during|
    singles[first] += 1
    verify.call(during, first)
    edits(during) do |second, after|
      orders[[first,second]] += 1
      verify.call(after, [first,second])
    end
    verify.call(during, :retained)
  end
  verify.call(before, :restored)
end
check([starts.size, singles.size, orders.size] == [65,6,36], "all changes and ordered pairs")
puts "PASS #{starts.size} starts, #{singles.values.sum} edits, #{orders.values.sum} pairs, #{orders.size} orders"

# Exercise the real producer, byte transfer and consumer. Only external
# commands are replaced. Every operation uses a fresh checkout directory.
class Slot
  include MacExtension
  attr_accessor :sdk, :triple, :unit, :recipe, :configuration, :can_build, :driver, :argument
  attr_accessor :compiler, :include_dir, :jobs, :collision
  attr_reader :commands, :probes, :installations

  def initialize
    @commands = []
    @probes = []
    @installations = []
    @compiler = "/usr/bin/c++"
    @include_dir = "#{Dir.pwd}/Cellar/llvm@21/21.1.8_1/include"
    @jobs = 1
    @sdk = "26A1"
    @triple = "arm64-apple-macosx26.0"
    @unit = "expanded headers"
    @recipe = "c++ -c -I.ci/llvm/include -o #{OBJECT} #{SOURCE}"
    @configuration = "llvm"
    @can_build = true
    @driver = "clang++"
    @argument = "-O0"
  end

  def probe(*argv)
    probes << argv
    case argv
    when ["/bin/sh", "-c", "command -v c++"] then compiler
    when [@configuration, "--includedir"] then include_dir
    when [{"CXXFLAGS" => "-I.ci/llvm/include"}, "/usr/bin/make", "-Bn", "llvm_ext"]
      @recipe + " -I#{include_dir} -std=c++17 -stdlib=libc++ -fno-exceptions -funwind-tables" \
        " -DEXPERIMENTAL_KEY_INSTRUCTIONS -D__STDC_CONSTANT_MACROS -D__STDC_FORMAT_MACROS -D__STDC_LIMIT_MACROS"
    when ["/usr/bin/xcrun", "-f", "c++"] then @driver
    when ["/usr/bin/xcrun", "--show-sdk-build-version"] then @sdk
    else
      raise Unknown unless argv.first == "/usr/bin/c++"
      if argv[1] == "-###"
        line = %("#{@driver}" "-cc1" "-triple" "#{@triple}" "#{@argument}" "#{include_dir}" ) +
               %("-fdebug-compilation-dir=#{Dir.pwd}" "-fcoverage-compilation-dir=#{Dir.pwd}")
        return Array.new(jobs, line).join("\n")
      end
      return @unit if argv[1,4] == ["-E", "-P", "-I.ci/llvm/include", SOURCE]
      raise Unknown
    end
  end

  def system(*args)
    commands << args
    File.binwrite(OBJECT, "local object") if can_build
    can_build
  end

  def install(path, bytes)
    installations << path
    File.binwrite(path, "a concurrent writer") if collision
    super
  end

  def run(mode)
    send(mode)
  end
end

def in_slot
  Dir.mktmpdir do |dir|
    Dir.chdir(dir) do
      FileUtils.mkdir_p(%w[.ci/compiler .ci/llvm .build src/llvm/ext Cellar/llvm@21/21.1.8_1/include])
      %w[Makefile clang++ src/llvm/ext/llvm_ext.cc].each { |path| File.write(path, path) }
      env = ENV.to_hash
      begin
        ENV.replace({"GITHUB_OUTPUT" => "output", "RUNNER_ENVIRONMENT" => "self-hosted", "RUNNER_OS" => "macOS",
                     "RUNNER_ARCH" => "ARM64", "GITHUB_REPOSITORY" => "example/repo", "GITHUB_SHA" => "f" * 40,
                     "GITHUB_RUN_ID" => "19", "GITHUB_RUN_ATTEMPT" => "1", "LLVM_CONFIG" => "llvm",
                     "LLVM_BOTTLE_SHA256" => B, "EXPECTED_SHA256" => A})
        yield Slot.new
      ensure
        ENV.replace(env)
      end
    end
  end
end

OBJECT = MacExtension::OBJECT
DOWNLOAD = MacExtension::DOWNLOAD
STAGED = ".build/llvm_ext.o"
receipt = object = nil
in_slot do |slot|
  check(!File.exist?(OBJECT), "initially clean")
  slot.run(:prepare)
  check(slot.commands == [[{"CXXFLAGS"=>"-I.ci/llvm/include"}, "/usr/bin/make", "llvm_ext"]], "build once")
  check(File.read(OBJECT) == "local object" && !File.exist?(STAGED), "prepared only")
  ENV["BUILT_EXTENSION"] = File.read("output").chomp.delete_prefix("built=")
  slot.run(:publish)
  receipt = File.readlines("output").last.chomp.delete_prefix("extension=")
  object = File.binread(STAGED)
  check(File.binread(OBJECT) == object && receipt.end_with?(":" + Digest::SHA256.hexdigest(object)), "published bytes")
end
in_slot do |slot|
  ENV["EXPECTED_EXTENSION"] = receipt
  File.binwrite(DOWNLOAD, object)
  slot.run(:restore)
  check(slot.commands.empty? && File.binread(OBJECT) == object, "verified original in another slot")
  refuse("unexpected existing object") { slot.run(:restore) }
end
in_slot do |slot|
  ENV["RUNNER_ENVIRONMENT"] = "github-hosted"
  slot.run(:prepare)
  slot.run(:publish)
  check(!File.exist?(STAGED) && !File.exist?("output") && slot.commands.empty?, "hosted skips handoff")
  slot.run(:restore)
  check(slot.commands == [["make", "llvm_ext"]] && File.exist?(OBJECT), "hosted fresh")
end
in_slot do |slot|
  slot.can_build = false
  refuse("extension build failed") { slot.run(:prepare) }
  refuse("extension build failed") { slot.run(:restore) }
  check(!File.exist?(OBJECT) && !File.exist?(STAGED), "failed make stops")
end

changes = {
  "RUNNER_ENVIRONMENT"=>"github-hosted", "RUNNER_ARCH"=>"X64", "RUNNER_OS"=>"Linux", "GITHUB_RUN_ID"=>"20",
  "GITHUB_RUN_ATTEMPT"=>"2", "GITHUB_SHA"=>"0" * 40, "GITHUB_REPOSITORY"=>"other/fork",
  "LLVM_BOTTLE_SHA256"=>C, "EXPECTED_SHA256"=>B, "LLVM_CONFIG"=>"unrecognized", "CXXFLAGS"=>"-g",
  :sdk=>"26A2", :triple=>"arm64-apple-macosx25.0", :unit=>"different header", :argument=>"-fnew",
  :recipe=>"c++ -g", :driver=>"absent driver", "Makefile"=>"changed", "clang++"=>"changed", MacExtension::SOURCE=>"changed"
}
changes.each do |input, value|
  [value, nil].each do |change|
    next if input == "CXXFLAGS" && change.nil?
    in_slot do |slot|
      ENV["EXPECTED_EXTENSION"] = receipt
      File.binwrite(DOWNLOAD, object)
      if input.is_a?(Symbol)
        slot.public_send("#{input}=", change.to_s)
      elsif File.file?(input)
        change ? File.write(input, change) : File.unlink(input)
      else
        ENV[input] = change
      end
      slot.run(:restore)
      check(slot.commands == [["make", "llvm_ext"]], "fresh on #{input}=#{change.inspect}")
    end
  end
end

{"invalid object"=>[:missing, :empty, :link, :directory], "invalid receipt"=>[:partial, :absent],
 "SHA-256 mismatch"=>[:changed]}.each do |expected, forms|
  forms.each do |form|
    in_slot do |slot|
      ENV["EXPECTED_EXTENSION"] = receipt
      case form
      when :empty then File.write(DOWNLOAD, "")
      when :link then File.binwrite("foreign", object); File.symlink("../../foreign", DOWNLOAD)
      when :directory then Dir.mkdir(DOWNLOAD)
      when :changed then File.binwrite(DOWNLOAD, object + "!")
      when :partial, :absent
        File.binwrite(DOWNLOAD, object)
        ENV["EXPECTED_EXTENSION"] = form == :partial ? A : nil
      end
      refuse(expected) { slot.run(:restore) }
      check(!File.exist?(OBJECT) && slot.commands.empty?, "refusal before install #{form}")
      check(slot.probes.empty? && !File.symlink?(MacExtension::INCLUDE), "refusal before probe #{form}")
    end
  end
end
in_slot do |slot|
  slot.run(:prepare)
  ENV["BUILT_EXTENSION"] = File.read("output").chomp.delete_prefix("built=")
  File.write(OBJECT, "different release object")
  refuse("SHA-256 mismatch") { slot.run(:publish) }
  File.unlink(OBJECT)
  refuse("invalid object") { slot.run(:publish) }
  ENV["BUILT_EXTENSION"] = A
  refuse("invalid receipt") { slot.run(:publish) }
  check(!File.exist?(STAGED), "unverified release bytes stay local")
end
puts "PASS Mac compiler handoff, restored bytes, compatibility, refusals and CI callers"

# A different well-formed run changes the key. Invalid inputs must also keep
# a producer from building and advertising a reusable object in the first place.
overrides = %w[CXX CXXFLAGS MAKEFLAGS CPATH CPLUS_INCLUDE_PATH CCC_OVERRIDE_OPTIONS]
identifiers = [nil, "", "0", "01", "-1", "a", "1\n"]
invalid_inputs = {
  "GITHUB_RUN_ID"=>identifiers, "GITHUB_RUN_ATTEMPT"=>identifiers,
  "GITHUB_SHA"=>[nil, "", "a"*39, "a"*41, "A"*40, "g"*40],
  "LLVM_BOTTLE_SHA256"=>[nil, "", "b"*63, "b"*65, "B"*64, "z"*64],
  :compiler=>["", "/opt/custom/c++"], :include_dir=>["Cellar/llvm@21/22.1.8_1/include", "other/include"],
  :jobs=>[0, 2]
}
overrides.each { |var| invalid_inputs[var] = ["x"] }
invalid_inputs.each do |name, variants|
  variants.each do |value|
    [:prepare, :restore].each do |role|
      in_slot do |slot|
        if name == :include_dir
          # A real directory ensures the shape, not existence, forces fallback.
          slot.include_dir = File.expand_path(value)
          FileUtils.mkdir_p(slot.include_dir)
        elsif name.is_a?(Symbol)
          slot.public_send("#{name}=", value)
        else
          ENV[name] = value
        end
        if role == :restore
          ENV["EXPECTED_EXTENSION"] = receipt
          File.binwrite(DOWNLOAD, object)
        end
        slot.run(role)
        reason = "#{role} #{name}=#{value.inspect}"
        check(!File.exist?("output") && !File.exist?(STAGED), "no receipt on #{reason}")
        if role == :prepare
          check(slot.commands.empty? && !File.exist?(OBJECT), "skip unsupported producer #{reason}")
        else
          check(slot.commands == [["make", "llvm_ext"]], "fresh on unsupported consumer #{reason}")
        end
      end
    end
  end
end
in_slot do |slot|
  overrides.each { |name| ENV[name] = "" }
  ENV["GITHUB_RUN_ID"] = ENV["GITHUB_RUN_ATTEMPT"] = "1"
  slot.run(:prepare)
  check(File.file?("output") && slot.commands.size == 1, "run and attempt start at one with empty overrides")
end
in_slot do |slot|
  ENV["EXPECTED_EXTENSION"] = receipt
  File.binwrite(DOWNLOAD, object)
  slot.collision = true
  refuse("unexpected existing object") { slot.run(:restore) }
  check(File.binread(OBJECT) == "a concurrent writer", "restore preserves a concurrent object")
end
puts "PASS #{invalid_inputs.values.map(&:size).sum} input refusals on both producer and consumer"

# Execute the same CLI as the workflow, including exact stderr and process
# status. Only the fresh make command is a stand-in in this isolated slot.
def cli(arguments, error = nil)
  cmd = ["/usr/bin/ruby", "--disable-gems", File.join(ROOT, "scripts/mac_extension.rb")]
  out, err, status = Open3.capture3(*cmd, *arguments)
  expected = error ? "macOS extension: #{error}\n" : ""
  check([status.exitstatus, out, err] == [error ? 1 : 0, "", expected],
        "CLI #{arguments.inspect} expected #{expected.inspect}, got #{[status.exitstatus,out,err].inspect}")
end

in_slot do
  ENV["RUNNER_ENVIRONMENT"] = "github-hosted"
  [[], ["unknown"], ["prepare","extra"]].each { |args| cli(args, "expected prepare, publish or restore") }
  cli(["prepare"])
  cli(["publish"])
  check(!File.exist?("output") && !File.exist?(STAGED), "unsupported CLI producer keeps only the compiler")
  ENV["EXPECTED_EXTENSION"] = A
  cli(["restore"], "invalid receipt")
  ENV["EXPECTED_EXTENSION"] = receipt
  cli(["restore"], "invalid object")
  File.binwrite(DOWNLOAD, object + "!")
  cli(["restore"], "SHA-256 mismatch")
  check(!File.exist?(OBJECT) && !File.exist?(".build/crystal"), "CLI refused before installation")

  Dir.mkdir("bin")
  File.write("bin/make", "#!/bin/sh\n[ \"$*\" = llvm_ext ] && echo fresh > #{OBJECT}\n")
  File.chmod(0755, "bin/make")
  ENV["PATH"] = File.expand_path("bin")
  File.binwrite(DOWNLOAD, object)
  cli(["restore"])
  check(File.read(OBJECT) == "fresh\n", "hosted restore uses the original recipe")
end
in_slot do |slot|
  bytes = "\xCF\xFA\xED\xFE\0\xFF".b
  File.binwrite(OBJECT, bytes)
  hash = Digest::SHA256.hexdigest(bytes)
  ENV["BUILT_EXTENSION"] = "#{C}:#{hash}"
  cli(["publish"])
  output = File.read("output")
  check(output == "extension=#{MacExtension.identity(C,A)}:#{hash}\n" && File.binread(STAGED) == bytes,
        "CLI publishes the exact binary bytes and receipt")
  File.binwrite(STAGED, "existing")
  cli(["publish"], "unexpected existing object")
  check(File.read("output") == output && File.read(STAGED) == "existing", "publisher preserves existing data")
  File.unlink(STAGED)
  File.symlink("absent", STAGED)
  refuse("unexpected existing object") { slot.run(:publish) }
  check(slot.installations.empty?, "publisher refuses existing output before install")
  check(File.symlink?(STAGED) && !File.exist?(".build/absent"), "publisher preserves the link")
  File.unlink(STAGED)
  slot.collision = true
  refuse("unexpected existing object") { slot.run(:publish) }
  check(File.read("output") == output && File.binread(STAGED) == "a concurrent writer", "publisher collision")
end
puts "PASS CLI arguments, successful routes, refusals, bytes and exclusive installation"
