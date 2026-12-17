require "./spec_helper"
require "crystal/digest/sha256"

{% skip_file unless flag?(:darwin) || (flag?(:linux) && !flag?(:android)) %}

private STD_DONOR = <<-CRYSTAL
  require "digest/sha1"
  require "crystal/mica/core"
  text = ARGV[0]
  puts Crystal::Mica::Core::UTF8.first_invalid_offset(text.to_slice)
  puts Digest::SHA1.hexdigest(text)
  CRYSTAL

private def std_build(root : String, label : String, source : String, options : Array(String), units : UInt8 = 4_u8) : Process::Result
  # Keep the recipient path (and thus DWARF) identical across the two
  # empty-cache builds. The publisher is still a separate program.
  directory = File.join(root, label == "clean" ? "cached" : label)
  cache = label == "publisher" ? "#{directory}-cache" : File.join(root, label, "cache")
  Dir.mkdir_p(directory)
  File.write(File.join(directory, "app.cr"), source)
  capture_result_within([crystal, "build", "app.cr", "--release", "-Dberyl_portable_hashes", "--release-units", units.to_s,
                         "--threads", "2", "--release-partition-workers", "2", "--stats", "--no-color", "-o", "program"] + options,
    chdir: directory, env: {"CRYSTAL_CACHE_DIR" => cache,
                            "CRYSTAL_PATH"      => "lib:#{File.expand_path("../../src", __DIR__)}"})
end

private def std_objects(root : String, label : String) : Array(String)
  Dir.glob(File.join(root, label, "cache", "*-app.cr", "*.o")).sort.map do |object|
    File.basename(object) + "=" + Crystal::Digest::SHA256.hexdigest(File.read(object))
  end
end

private def expect_std_program(root : String, label : String) : Nil
  run = capture_result_within([File.join(root, label, "program"), "abc"])
  run.status.success?.should be_true
  run.output.should contain("a9993e364706816aba3e25717850c26c9cd0d89d")
  run.output.should contain("recipient")
end

describe "crystal build --prebuilt-std" do
  it "reuses a named object at four partitions and checks every linked byte with a fresh build" do
    with_tempfile("std-round-trip") do |root|
      bundle = File.join(root, "bundle")
      donor = std_build(root, "publisher", STD_DONOR, ["--export-prebuilt-std", bundle])
      donor.status.success?.should be_true, donor.error
      pin = Crystal::Digest::SHA256.hexdigest(File.read(File.join(bundle, "manifest.json")))
      donor.error.should contain(pin)
      options = ["--prebuilt-std", bundle, "--prebuilt-std-sha256", pin]
      program = STD_DONOR + "\nputs \"recipient\"\n"
      clean = std_build(root, "clean", program, ["--std-units"])
      clean.status.success?.should be_true, clean.error
      cached = std_build(root, "cached", program, options)
      cached.status.success?.should be_true, cached.error
      cached.error.should contain("prebuilt std: kept utf8")
      cached.error.should contain("prebuilt std: kept sha1")
      cached.output.should contain("2/4 release partitions")
      objects = std_objects(root, "cached")
      objects.size.should eq(4)
      objects.should eq(std_objects(root, "clean"))
      digest_object = Dir.glob(File.join(root, "cached", "cache", "*-app.cr", "*.p3of4.o")).first
      bytes = File.read(digest_object)
      bytes.includes?("compress_with_portable_code").should be_true
      File.read(File.join(bundle, "manifest.json")).should contain(Crystal::Digest::SHA256.hexdigest(bytes))
      expect_std_program(root, "cached")

      changed = program + "module Crystal::Mica::Core::UTF8\nend\n"
      # A matching warm record from the prior import must not survive
      # an empty reopening, even when it produces identical bitcode.
      validator = Dir.glob(File.join(root, "cached", "cache", "*-app.cr", "*.p2of4.o")).first
      published_at = File.info(validator).modification_time
      warm = std_build(root, "cached", changed, options)
      warm.status.success?.should be_true, warm.error
      warm.error.should contain("utf8 reopened or overridden Crystal::Mica::Core::UTF8")
      warm.error.should contain("kept sha1")
      File.info(validator).modification_time.should_not eq(published_at)
      expect_std_program(root, "cached")

      reopened = std_build(root, "reopened", changed, options)
      reopened.status.success?.should be_true, reopened.error
      reopened.error.should contain("utf8 reopened or overridden Crystal::Mica::Core::UTF8")
      reopened.error.should_not contain("kept utf8")
      reopened.error.should contain("kept sha1")
      expect_std_program(root, "reopened")

      overridden = program + "def Crystal::Mica::Core::UTF8.extra_method\n  42\nend\n"
      explicit = std_build(root, "explicit", overridden, options)
      explicit.status.success?.should be_true, explicit.error
      explicit.error.should contain("utf8 reopened or overridden")
      explicit.error.should_not contain("kept utf8")
      expect_std_program(root, "explicit")

      # A real replacement still calls the original implementation. The
      # executable must return the replacement's value even on a valid input.
      replacement = program + <<-CRYSTAL
        module Crystal::Mica::Core::UTF8
          def self.first_invalid_offset(bytes : Bytes) : Int32?
            previous_def || 42
          end
        end
        CRYSTAL
      replaced = std_build(root, "replacement", replacement, options)
      replaced.status.success?.should be_true, replaced.error
      replaced.error.should contain("utf8 reopened or overridden")
      replaced.error.should_not contain("kept utf8")
      output = capture_result_within([File.join(root, "replacement", "program"), "abc"])
      output.status.success?.should be_true
      output.output.should contain("42\n")

      # Requiring HTTP changes the program type table and the constants
      # reachable from it. Its dead constant expressions cannot be allowed
      # to pollute the validation unit's hash.
      wider = "require \"http/server\"\n" + program + "puts HTTP::Server.name\n"
      larger = std_build(root, "wider", wider, options)
      larger.status.success?.should be_true, larger.error
      larger.error.should contain("prebuilt std: kept utf8")
      expect_std_program(root, "wider")

      # A tight budget can move simplification into a fresh process. The
      # same live IR must retain its identity across that extra round trip.
      bounded = std_build(root, "bounded", wider, options + ["--memory-budget", "256M"])
      bounded.status.success?.should be_true, bounded.error
      bounded.error.should contain("prebuilt std: kept utf8")
      expect_std_program(root, "bounded")

      {"missing" => ["--prebuilt-std", bundle], "wrong" => ["--prebuilt-std", bundle, "--prebuilt-std-sha256", "0" * 64]}.each do |label, flags|
        rebuilt = std_build(root, label, program, flags)
        rebuilt.status.success?.should be_true, rebuilt.error
        rebuilt.error.should contain(label == "missing" ? "missing manifest SHA256" : "manifest SHA256 mismatch")
        rebuilt.output.should contain("0/4 release partitions")
        rebuilt.error.should_not contain("prebuilt std: kept")
        expect_std_program(root, label)
      end
    end
  end

  it "refuses publication when code generation is disabled" do
    with_tempfile("std-check-only") do |root|
      bundle = File.join(root, "bundle")
      check = std_build(root, "publisher", STD_DONOR, ["--no-codegen", "--export-prebuilt-std", bundle])
      check.status.success?.should be_false
      check.error.should contain("--std-units requires a cacheable, non-incremental --release build with at least four partitions")
      File.exists?(bundle).should be_false
    end
  end

  it "reserves the package switches for build, which captures the environment" do
    with_tempfile("std-build-only") do |root|
      Dir.mkdir(root)
      File.write(File.join(root, "app.cr"), "puts 1")
      bundle = File.join(root, "bundle")
      invocation = capture_result_within([crystal, "run", "app.cr", "--release", "--export-prebuilt-std", bundle],
        chdir: root, env: {"CRYSTAL_CACHE_DIR" => File.join(root, "cache")})
      invocation.status.success?.should be_false
      invocation.error.should contain("standard library unit options require the build command")
      File.exists?(bundle).should be_false
    end
  end

  it "rejects three partitions and an orphan manifest hash" do
    with_tempfile("std-invalid") do |root|
      small = std_build(root, "small", STD_DONOR, ["--std-units"], 3_u8)
      small.status.success?.should be_false
      small.error.should contain("at least four partitions")
      missing = std_build(root, "missing", STD_DONOR, ["--prebuilt-std-sha256", "0" * 64])
      missing.status.success?.should be_false
      missing.error.should contain("requires --prebuilt-std")
    end
  end
end
