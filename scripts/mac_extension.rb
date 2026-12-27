# frozen_string_literal: true

require "digest"
require "json"
require "open3"
require "shellwords"

# Only the macOS build can supply a receipt, via its job outputs. The worker
# verifies the downloaded bytes even if its own inputs require a fresh build.
module MacExtension
  SOURCE = "src/llvm/ext/llvm_ext.cc"
  OBJECT = "src/llvm/ext/llvm_ext.o"
  DOWNLOAD = ".ci/compiler/llvm_ext.o"
  INCLUDE = ".ci/llvm/include"
  FLAGS = {"CXXFLAGS" => "-I#{INCLUDE}"}.freeze
  SHA = /\A[0-9a-f]{64}\z/
  PAIR = /\A([0-9a-f]{64}):([0-9a-f]{64})\z/
  class Invalid < StandardError; end
  class Unknown < StandardError; end
  module_function

  def digest(data)
    Digest::SHA256.hexdigest(JSON.generate(data))
  end

  def identity(inputs, compiler)
    digest([inputs, compiler]) if inputs && compiler&.match?(SHA)
  end

  # Ordered rules. Each test gets the receipt, the actual object digest
  # (nil for absent, false for invalid), and a freshly observed input key.
  RULES = [
    ["no handoff", :build, ->(pair, bytes, _) { pair.empty? && bytes.nil? }],
    ["complete independent digests", "invalid receipt", ->(pair, _, _) { !PAIR.match?(pair) }],
    ["regular nonempty object", "invalid object", ->(_, bytes, _) { !bytes }],
    ["exact downloaded bytes", "SHA-256 mismatch", ->(pair, bytes, _) { pair.split(":").last != bytes }],
    ["same build inputs", :reuse, ->(pair, _, key) { pair.split(":").first == key }],
    ["fresh on uncertainty", :build, ->(*) { true }]
  ].freeze

  def decision(receipt, bytes, key)
    RULES.find { |_, _, applies| applies.call(receipt, bytes, key) }.fetch(1)
  end

  def output(name, value)
    File.open(ENV.fetch("GITHUB_OUTPUT"), "a") { |f| f.puts("#{name}=#{value}") }
  end

  def read_object(path)
    stat = File.lstat(path)
    return false unless stat.file? && stat.size.positive?
    File.binread(path)
  rescue Errno::ENOENT
    nil
  end

  def install(path, bytes)
    File.open(path, "wbx", 0644) { |f| f.write(bytes) }
    raise Invalid, "SHA-256 mismatch" unless read_object(path) == bytes
  rescue Errno::EEXIST
    # A second writer may have claimed this path since the check.
    raise Invalid, "unexpected existing object"
  end

  def probe(*args)
    out, err, status = Open3.capture3(*args)
    raise Unknown unless status.success?
    args.include?("-###") ? err.strip : out.strip
  end

  # Ask Make for the recipe and Clang for the actual target, flags and
  # preprocessed translation unit. A version string cannot identify an SDK.
  def local_inputs
    return unless ENV.values_at("RUNNER_ENVIRONMENT", "RUNNER_OS", "RUNNER_ARCH") == %w[self-hosted macOS ARM64]
    return unless %w[CXX CXXFLAGS MAKEFLAGS CPATH CPLUS_INCLUDE_PATH CCC_OVERRIDE_OPTIONS].all? { |k| ENV[k].to_s.empty? }
    repo, commit, run, attempt, bottle = ENV.values_at("GITHUB_REPOSITORY", "GITHUB_SHA", "GITHUB_RUN_ID",
                                                       "GITHUB_RUN_ATTEMPT", "LLVM_BOTTLE_SHA256")
    return if repo.to_s.empty? || !commit&.match?(/\A[0-9a-f]{40}\z/) || !bottle&.match?(SHA)
    return unless [run, attempt].all? { |v| v&.match?(/\A[1-9][0-9]*\z/) }
    return unless probe("/bin/sh", "-c", "command -v c++") == "/usr/bin/c++"

    config = ENV.fetch("LLVM_CONFIG", "")
    return if config.empty?
    include_dir = probe(config, "--includedir")
    return unless include_dir.match?(%r{\A/[A-Za-z0-9./_@+-]+/Cellar/llvm@21/21\.[0-9.]+(_[0-9]+)?/include\z})
    return unless File.directory?(include_dir)
    recipe = probe(FLAGS, "/usr/bin/make", "-Bn", "llvm_ext").split
    flags = ["-I#{include_dir}"] + %w[-std=c++17 -stdlib=libc++ -fno-exceptions -funwind-tables
                                     -DEXPERIMENTAL_KEY_INSTRUCTIONS -D__STDC_CONSTANT_MACROS
                                     -D__STDC_FORMAT_MACROS -D__STDC_LIMIT_MACROS]
    return unless recipe == ["c++", "-c", FLAGS.fetch("CXXFLAGS"), "-o", OBJECT, SOURCE] + flags

    # Use the same spelling of __FILE__ in LLVM diagnostics on every slot.
    File.symlink(include_dir, INCLUDE)
    driver = probe("/usr/bin/xcrun", "-f", "c++")
    sdk = probe("/usr/bin/xcrun", "--show-sdk-build-version")
    return if sdk.empty? || driver.empty?
    command = probe("/usr/bin/c++", "-###", *recipe.drop(1)).lines
    jobs = command.select { |line| line.include?('"-cc1"') }
    return unless jobs.size == 1
    cc1 = Shellwords.split(jobs.first)
    return unless cc1.each_cons(2).any? { |a,b| a == "-triple" && b.start_with?("arm64-apple-macosx") }
    # These three paths are private to the checkout. All effective header
    # contents, including expanded source locations, must still match.
    cc1.map! do |arg|
      case arg
      when include_dir then INCLUDE
      when "-fdebug-compilation-dir=#{Dir.pwd}" then "-fdebug-compilation-dir=."
      when "-fcoverage-compilation-dir=#{Dir.pwd}" then "-fcoverage-compilation-dir=."
      else arg
      end
    end
    unit = probe("/usr/bin/c++", "-E", "-P", FLAGS.fetch("CXXFLAGS"), SOURCE, *flags)
    return if unit.empty?
    digest([repo, commit, run, attempt, bottle, Digest::SHA256.file("Makefile").hexdigest,
            Digest::SHA256.file(SOURCE).hexdigest, Digest::SHA256.file(driver).hexdigest, sdk,
            cc1, Digest::SHA256.hexdigest(unit)])
  rescue Unknown, SystemCallError, ArgumentError
    nil
  end

  # Prepare the object used by both compiler builds. Unsupported producers
  # leave it to the ordinary make crystal dependency.
  def prepare
    inputs = local_inputs
    return unless inputs
    raise Invalid, "unexpected existing object" unless read_object(OBJECT).nil?
    raise Invalid, "extension build failed" unless system(FLAGS, "/usr/bin/make", "llvm_ext")
    bytes = read_object(OBJECT)
    raise Invalid, "invalid object" unless bytes
    output("built", "#{inputs}:#{Digest::SHA256.hexdigest(bytes)}")
  end

  # Check that the release build left the original bytes intact. Bind the
  # independent receipt to the signed compiler before sharing either file.
  def publish
    built = ENV["BUILT_EXTENSION"].to_s
    return if built.empty?
    pair = PAIR.match(built)
    raise Invalid, "invalid receipt" unless pair && (key = identity(pair[1], ENV["EXPECTED_SHA256"]))
    bytes = read_object(OBJECT)
    raise Invalid, "invalid object" unless bytes
    raise Invalid, "SHA-256 mismatch" unless Digest::SHA256.hexdigest(bytes) == pair[2]
    raise Invalid, "unexpected existing object" unless read_object(".build/llvm_ext.o").nil?
    install(".build/llvm_ext.o", bytes)
    output("extension", "#{key}:#{pair[2]}")
  end

  def restore
    receipt = ENV["EXPECTED_EXTENSION"].to_s
    bytes = read_object(DOWNLOAD)
    sha = bytes && Digest::SHA256.hexdigest(bytes)
    pair = PAIR.match(receipt)
    key = identity(local_inputs, ENV["EXPECTED_SHA256"]) if pair && sha == pair[2]
    action = decision(receipt, sha, key)
    raise Invalid, action if action.is_a?(String)
    raise Invalid, "unexpected existing object" unless read_object(OBJECT).nil?
    if action == :reuse
      install(OBJECT, bytes)
      puts "Verified LLVM extension SHA-256 #{sha}"
    else
      raise Invalid, "extension build failed" unless system("make", "llvm_ext")
    end
  end
end

if $PROGRAM_NAME == __FILE__
  begin
    case ARGV
    when ["prepare"] then MacExtension.prepare
    when ["publish"] then MacExtension.publish
    when ["restore"] then MacExtension.restore
    else raise MacExtension::Invalid, "expected prepare, publish or restore"
    end
  rescue MacExtension::Invalid => e
    abort "macOS extension: #{e.message}"
  end
end
