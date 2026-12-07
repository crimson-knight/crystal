#!/usr/bin/ruby
# frozen_string_literal: true

# Probe for card F2: does every build-shape flag change the cache identity?
#
# For each case: build incrementally with the base flags, build again in the
# same cache with only the flag under test flipped, and compare the binary
# with a clean build (emptied cache) made with the flipped flags. Then flip back
# and compare with a clean build made with the base flags.
#
# Every build uses one cache path and one output path, and every case that does
# not test debug information adds --no-debug: a binary with debug information
# records the modification times of its object files, so two clean builds differ.
# Cached object files are compared by name and content as well.
#
# A flag is shape-changing when the clean builds differ, shape-neutral when
# they match. A shape-neutral flag should also leave every cached object
# file untouched.
#
# Usage: build_shape_identity_probe.rb COMPILER WORK_DIRECTORY [CASE_NAME_PATTERN]

require "digest"
require "fileutils"
require "open3"

COMPILER = File.expand_path(ARGV.fetch(0))
WORK = File.expand_path(ARGV.fetch(1))
PATTERN = ARGV[2] && Regexp.new(ARGV[2])

PROGRAM = <<~CRYSTAL
  require "./helper"

  class Account
    getter balance : Int64

    def initialize(@name : String, @balance : Int64)
    end

    def deposit(amount : Int64) : Nil
      @balance += amount
    end

    def summary : String
      "\#{@name}: \#{Helper.format(@balance)}"
    end
  end

  list_of_accounts = [Account.new("first", 10_i64), Account.new("second", 32_i64)]
  list_of_accounts.each { |account| account.deposit(ARGV.size.to_i64 + 5) }
  puts list_of_accounts.map(&.summary).join(", ")
  puts Helper.sum(list_of_accounts.map(&.balance))
  {% if flag?(:shape_probe) %}
    puts "shape_probe flag is set"
  {% end %}
CRYSTAL

HELPER = <<~CRYSTAL
  module Helper
    def self.format(value : Int64) : String
      value.to_s.rjust(6, '0')
    end

    def self.sum(list_of_values : Array(Int64)) : Int64
      list_of_values.sum
    end
  end
CRYSTAL

RELEASE = %w[--release].freeze

# name, base flags, flipped flags, base environment, flipped environment
CASES = [
  # Controls: no setting changes. The sixth element names what happens to the source between
  # the first and the second build in the shared cache.
  ["control: build twice", [], [], {}, {}, :nothing],
  ["control: touch helper.cr", [], [], {}, {}, :touch],
  ["control: edit helper.cr and put it back", [], [], {}, {}, :edit_and_revert],
  ["control: build twice (release)", RELEASE, RELEASE, {}, {}, :nothing],
  ["control: touch helper.cr (release)", RELEASE, RELEASE, {}, {}, :touch],
  ["control: edit helper.cr and put it back (release)", RELEASE, RELEASE, {}, {}, :edit_and_revert],
  ["--release on", [], %w[--release]],
  ["--release off", %w[--release], []],
  ["-O0 to -O1", %w[-O0], %w[-O1]],
  ["-O1 to -O2", %w[-O1], %w[-O2]],
  ["-O2 to -O3", %w[-O2], %w[-O3]],
  ["-O3 to -Os", %w[-O3], %w[-Os]],
  ["-Os to -Oz", %w[-Os], %w[-Oz]],
  ["-O3 to --release", %w[-O3], %w[--release]],
  ["--release-units 8 to 4", RELEASE, RELEASE + %w[--release-units 4]],
  ["--release-units 8 to 1", RELEASE, RELEASE + %w[--release-units 1]],
  ["--no-release-partitions", RELEASE, RELEASE + %w[--no-release-partitions]],
  ["--no-release-islands (whole module)", RELEASE + %w[--no-release-partitions], RELEASE + %w[--no-release-partitions --no-release-islands]],
  ["--release-partition-workers 1", RELEASE, RELEASE + %w[--release-partition-workers 1]],
  ["--mcpu native (debug)", [], %w[--mcpu native]],
  ["--mcpu native (release)", RELEASE, RELEASE + %w[--mcpu native]],
  ["--mcpu apple-m1 to apple-m4 (release)", RELEASE + %w[--mcpu apple-m1], RELEASE + %w[--mcpu apple-m4]],
  ["--mattr +sha3 (release)", RELEASE, RELEASE + %w[--mattr +sha3]],
  ["--mattr -neon,-fp-armv8 off to +lse (debug)", [], %w[--mattr +lse]],
  ["--debug", [], %w[--debug]],
  ["--no-debug", [], %w[--no-debug]],
  ["--debug to --no-debug (release)", RELEASE + %w[--debug], RELEASE + %w[--no-debug]],
  ["--frame-pointers always", [], %w[--frame-pointers always]],
  ["--frame-pointers non-leaf (release)", RELEASE, RELEASE + %w[--frame-pointers non-leaf]],
  ["--single-module (debug)", [], %w[--single-module]],
  ["--single-module (-O2)", %w[-O2], %w[-O2 --single-module]],
  ["--threads 1", [], %w[--threads 1]],
  ["--threads 1 (release)", RELEASE, RELEASE + %w[--threads 1]],
  ["--threads 2 (release)", RELEASE, RELEASE + %w[--threads 2]],
  ["-D shape_probe", [], %w[-D shape_probe]],
  ["-D shape_probe (release)", RELEASE, RELEASE + %w[-D shape_probe]],
  ["-D unused_flag", [], %w[-D unused_flag]],
  ["--memory-budget 2G", [], %w[--memory-budget 2G]],
  ["--memory-budget 2G (release)", RELEASE, RELEASE + %w[--memory-budget 2G]],
  ["--object-memory-budget 256", [], %w[--object-memory-budget 256]],
  ["--no-object-stage-handoff", [], %w[--no-object-stage-handoff]],
  ["--resident-modules 1", [], %w[--resident-modules 1]],
  ["--resident-ir-mb 1", [], %w[--resident-ir-mb 1]],
  ["--module-segment-instructions 200", [], %w[--module-segment-instructions 200]],
  ["--module-segment-instructions 200 (release)", RELEASE, RELEASE + %w[--module-segment-instructions 200]],
  ["--link-flags -Wl,-dead_strip", [], ["--link-flags", "-Wl,-dead_strip"]],
  ["--mcmodel large", [], %w[--mcmodel large]],
  ["--dsymutil", [], %w[--dsymutil]],
  ["--error-trace", [], %w[--error-trace]],
  ["CRYSTAL_SHARE_OWNER_SHAPES=0", [], [], {}, {"CRYSTAL_SHARE_OWNER_SHAPES" => "0"}],
  ["CRYSTAL_SHARE_BLOCK_INSTANCES=0", [], [], {}, {"CRYSTAL_SHARE_BLOCK_INSTANCES" => "0"}],
  ["CRYSTAL_LAZY_DEF_BODIES=0", [], [], {}, {"CRYSTAL_LAZY_DEF_BODIES" => "0"}],
  ["CRYSTAL_IR_SKIP=0", [], [], {}, {"CRYSTAL_IR_SKIP" => "0"}],
  ["CRYSTAL_LINE_PATCH=0", [], [], {}, {"CRYSTAL_LINE_PATCH" => "0"}],
  ["CRYSTAL_PROC_LITERALS_IN_MAIN=1", [], [], {}, {"CRYSTAL_PROC_LITERALS_IN_MAIN" => "1"}],
  ["CRYSTAL_MAIN_PARTS=0", [], [], {}, {"CRYSTAL_MAIN_PARTS" => "0"}],
  ["CRYSTAL_MAIN_PART_NODES=64", [], [], {}, {"CRYSTAL_MAIN_PART_NODES" => "64"}],
  ["CRYSTAL_DEFER_DEEP_CODEGEN=0", [], [], {}, {"CRYSTAL_DEFER_DEEP_CODEGEN" => "0"}],
  ["CRYSTAL_PARALLEL_PARSE=0", [], [], {}, {"CRYSTAL_PARALLEL_PARSE" => "0"}],
  ["CRYSTAL_TRIM_PROC_LITERAL_VARS=0", [], [], {}, {"CRYSTAL_TRIM_PROC_LITERAL_VARS" => "0"}],
  ["CRYSTAL_RELEASE_INFERENCE_STATE=0", [], [], {}, {"CRYSTAL_RELEASE_INFERENCE_STATE" => "0"}],
  ["CRYSTAL_SIGNATURE_TRACKING=1", [], [], {}, {"CRYSTAL_SIGNATURE_TRACKING" => "1"}],
  ["CRYSTAL_MACRO_SOURCE_IN_MEMORY=1", [], [], {}, {"CRYSTAL_MACRO_SOURCE_IN_MEMORY" => "1"}],
  ["CRYSTAL_OWNER_SHAPES_IGNORE_CAST_LOCATION=1", [], [], {}, {"CRYSTAL_OWNER_SHAPES_IGNORE_CAST_LOCATION" => "1"}],
  ["CRYSTAL_INFER_REUSE=1", [], [], {}, {"CRYSTAL_INFER_REUSE" => "1"}],
  ["CRYSTAL_INFER_PERSIST=1", [], [], {}, {"CRYSTAL_INFER_PERSIST" => "1"}],
  ["CRYSTAL_MEMORY_BUDGET=2G", [], [], {}, {"CRYSTAL_MEMORY_BUDGET" => "2G"}],
].freeze

SOURCE_DIRECTORY = File.join(WORK, "source")
BINARY = File.join(WORK, "source", "program")

def write_program
  FileUtils.mkdir_p(SOURCE_DIRECTORY)
  File.write(File.join(SOURCE_DIRECTORY, "program.cr"), PROGRAM)
  File.write(File.join(SOURCE_DIRECTORY, "helper.cr"), HELPER)
  past = Time.now - 3600
  Dir.glob(File.join(SOURCE_DIRECTORY, "*.cr")).each { |path| File.utime(past, past, path) }
end

# Returns {sha256 of the binary, program output, error text or nil}.
# A clean build starts without an executable. The builds that follow in the shared cache find
# the executable of the build before at the output path, as a developer's second build does.
def build(flags, environment, keep_executable: false)
  FileUtils.rm_f(BINARY) unless keep_executable
  FileUtils.rm_rf("#{BINARY}.dwarf")
  FileUtils.rm_rf("#{BINARY}.dSYM")
  env = {"CRYSTAL_CACHE_DIR" => CACHE}.merge(environment || {})
  command = [COMPILER, "build", "--incremental", *flags, "-o", BINARY, File.join(SOURCE_DIRECTORY, "program.cr")]
  output, status = Open3.capture2e(env, *command)
  return [nil, nil, "build failed: #{output.lines.last(3).join(" ").gsub(/\s+/, " ").strip[0, 200]}"] unless status.success? && File.exist?(BINARY)

  run_output, run_status = Open3.capture2e(BINARY)
  [Digest::SHA256.file(BINARY).hexdigest, run_status.success? ? run_output : "exit #{run_status.exitstatus}: #{run_output}", nil]
end

CACHE = File.join(WORK, "cache")

# Object file name => {sha256, modification time}.
def object_snapshot
  Dir.glob(File.join(CACHE, "**", "*.o")).to_h do |path|
    [File.basename(path), [Digest::SHA256.file(path).hexdigest, File.mtime(path).to_f]]
  end
end

def empty_cache
  FileUtils.rm_rf(CACHE)
  FileUtils.mkdir_p(CACHE)
end

# Copies every cached object file to WORK/objects/<label> and returns that folder.
def copy_of_objects(label)
  folder = File.join(WORK, "objects", label)
  FileUtils.rm_rf(folder)
  FileUtils.mkdir_p(folder)
  Dir.glob(File.join(CACHE, "**", "*.o")).each { |path| FileUtils.cp(path, folder) }
  folder
end

# Keeps both copies of every object that differs from the clean build's, for a later diff:
# WORK/differing/<case>/<object>.clean.o and <object>.incremental.o.
def keep_differing_objects(name, clean_folder, clean)
  cached = object_snapshot
  list_of_differing = clean.keys.select { |object| cached[object] && cached[object][0] != clean[object][0] }
  return if list_of_differing.empty?
  folder = File.join(WORK, "differing", name.gsub(/[^\w.=-]+/, "_"))
  FileUtils.rm_rf(folder)
  FileUtils.mkdir_p(folder)
  list_of_differing.first(6).each do |object|
    FileUtils.cp(File.join(clean_folder, object), File.join(folder, "#{object}.clean.o"))
    FileUtils.cp(Dir.glob(File.join(CACHE, "**", object)).first, File.join(folder, "#{object}.incremental.o"))
  end
end

# Objects of the clean build that the cache holds with other content, or lacks.
def count_of_objects_differing(clean, cached)
  clean.count { |name, (digest, _)| cached[name].nil? || cached[name][0] != digest }
end

write_program
rows = []
CASES.each_with_index do |(name, base_flags, flipped_flags, base_env, flipped_env, source_change), index|
  next if PATTERN && name !~ PATTERN

  unless (base_flags + flipped_flags).any? { |flag| flag.include?("debug") || flag == "--dsymutil" }
    base_flags += ["--no-debug"]
    flipped_flags += ["--no-debug"]
  end

  empty_cache
  clean_base, clean_base_output, error = build(base_flags, base_env)
  empty_cache
  clean_flipped, clean_flipped_output, flipped_error = build(flipped_flags, flipped_env) unless error
  clean_flipped_objects = object_snapshot
  clean_flipped_object_files = copy_of_objects("clean")
  empty_cache
  clean_flipped_again, = build(flipped_flags, flipped_env) unless error || flipped_error
  objects_deterministic = count_of_objects_differing(clean_flipped_objects, object_snapshot).zero?
  error ||= flipped_error
  if error
    rows << [name, "error", "-", "-", "-", "-", error]
    warn "#{index + 1}/#{CASES.size} #{name}: #{error}"
    next
  end

  empty_cache
  build(base_flags, base_env)
  helper = File.join(SOURCE_DIRECTORY, "helper.cr")
  later = Time.now + 5
  case source_change
  when :touch
    File.utime(later, later, helper)
  when :edit_and_revert
    File.write(helper, HELPER.sub("rjust(6", "rjust(7"))
    File.utime(later, later, helper)
    build(base_flags, base_env, keep_executable: true)
    File.write(helper, HELPER)
    File.utime(later + 5, later + 5, helper)
  end
  before = object_snapshot
  after_flip, after_flip_output, = build(flipped_flags, flipped_env, keep_executable: true)
  keep_differing_objects(name, clean_flipped_object_files, clean_flipped_objects)
  after = object_snapshot
  rebuilt = clean_flipped_objects.keys.count { |object| after[object] && (before[object].nil? || before[object][1] != after[object][1]) }
  stale_objects = count_of_objects_differing(clean_flipped_objects, after)
  after_flip_back, = build(base_flags, base_env, keep_executable: true)
  write_program if source_change

  binary_deterministic = clean_flipped == clean_flipped_again
  shape = clean_base == clean_flipped && clean_base_output == clean_flipped_output ? "neutral" : "changing"
  flip_matches = after_flip == clean_flipped && after_flip_output == clean_flipped_output
  flip_back_matches = after_flip_back == clean_base
  verdict =
    if after_flip_output != clean_flipped_output
      "OUTPUT MISMATCH"
    elsif objects_deterministic && stale_objects.positive?
      "STALE OBJECTS"
    elsif !binary_deterministic
      "clean binaries differ run to run; objects #{objects_deterministic ? "match" : "differ run to run too"}"
    elsif flip_matches && flip_back_matches
      "keyed"
    else
      "STALE BINARY#{flip_matches ? "" : " after flip"}#{flip_back_matches ? "" : " after flip back"}"
    end
  rows << [name, shape, flip_matches ? "yes" : "NO", flip_back_matches ? "yes" : "NO",
           "#{rebuilt}/#{clean_flipped_objects.size}", "#{stale_objects}/#{clean_flipped_objects.size}", verdict]
  warn "#{index + 1}/#{CASES.size} #{name}: #{shape}, #{verdict}, rebuilt #{rebuilt}, differing #{stale_objects} of #{clean_flipped_objects.size}"
end

compiler_binary = File.join(File.dirname(File.realpath(COMPILER)), "..", "libexec", "agent-crystal-bin")
compiler_binary = COMPILER unless File.exist?(compiler_binary)
lines = []
lines << "Compiler: `#{COMPILER}`, sha256 `#{Digest::SHA256.file(compiler_binary).hexdigest}`"
lines << ""
lines << "| Flag flipped | Shape | Flip equals clean build | Flip back equals clean build | Objects rebuilt on the flip | Objects differing from the clean build | Verdict |"
lines << "|---|---|---|---|---|---|---|"
rows.each { |row| lines << "| #{row.join(" | ")} |" }
File.write(File.join(WORK, "build-shape-identity-probe.md"), lines.join("\n") + "\n")
puts lines
