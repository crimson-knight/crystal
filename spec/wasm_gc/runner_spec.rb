#!/usr/bin/env ruby
# frozen_string_literal: true

# Hand-written controls, never counted as compiler passes. Run on a machine
# with the same pinned validator and browsers used for the ladder.
require_relative "run_ladder"
require "rbconfig"

def assert(condition, message)
  raise message unless condition
  puts "ok  #{message}"
end

def expect_failure(needle)
  begin
    yield
  rescue StandardError => e
    assert(e.message.include?(needle), "refused #{needle}")
    return
  end
  raise "accepted #{needle}"
end

Dir.mktmpdir("wasmgc-control-") do |root|
  wat = File.read(File.join(__dir__, "fixtures/hello.wat"))
  fake = File.join(root, "fixture")
  File.write(fake, <<~'RUBY')
    #!/usr/bin/env ruby
    abort "wrong compiler command" unless ARGV.size == 8 &&
      ARGV.take(5) == %w[build --target wasm32-gc --prelude wasm_gc/prelude] &&
      ARGV[5].end_with?(".cr") && ARGV[6] == "-o"
    exec "wasm-tools", "parse", ARGV[5], "-o", ARGV[7]
  RUBY
  File.chmod(0o755, fake)
  runner = Ladder.new(fake, root: root)
  [1, 16].each do |id|
    prefix = File.join(root, format("%02d_control", id))
    File.write("#{prefix}.cr", wat)
    File.binwrite("#{prefix}.out", "hello\n")
  end
  puts "Hand-written control at both selection edges"
  assert(runner.run([1, 16]), "hello with split writes and nonzero offsets")
  File.binwrite(File.join(root, "01_control.out"), "Hello\n")
  puts "Deliberately wrong first byte"
  cli = File.join(root, "run_ladder.rb")
  FileUtils.cp(File.join(__dir__, "run_ladder.rb"), cli)
  FileUtils.cp(Ladder::HOST, root)
  Dir.mkdir(File.join(root, "ladder"))
  FileUtils.cp(Dir.glob(File.join(root, "01_control.*")), File.join(root, "ladder"))
  table = File.join(root, "wrong.txt")
  system(RbConfig.ruby, cli, "--compiler", fake, "--rung", "01", out: table, err: [:child, :out])
  status = $?.exitstatus
  text = File.read(table)
  puts text
  assert(status == 1 && text.match?(/01_control\s+ok\s+ok\s+FAIL\s+FAIL/) &&
         text.scan("stdout byte 0: expected 72, got 104").size == 2,
         "both engines report the wrong byte and CLI exits 1")
  expect_failure("byte 5") { runner.compare({"stdout" => "hello".bytes, "stderr" => [], "code" => 0}, "hello\n") }
  expect_failure("exit 256") { runner.compare({"stdout" => [], "stderr" => [], "code" => 256}, "") }

  # Put non-text data on fd 2, then exit. The following unreachable must never run.
  binary = wat.sub('_hello') { '_\00\80\ff\c3\a9' }.gsub('call $write (i32.const 1)', 'call $write (i32.const 2)')
  binary = binary.sub('call $exit (i32.const 0)', 'call $exit (i32.const 1)')
  File.write(File.join(root, "raw.wat"), binary)
  module_bytes = Ladder.command("wasm-tools", "parse", File.join(root, "raw.wat"))
  %w[Node Chrome].each do |engine|
    result = runner.execute(engine, root, module_bytes)
    assert(result == {"stdout" => [], "stderr" => [0, 128, 255, 195, 169, 10], "code" => 1},
           "#{engine} preserves binary stderr and exit 1")
    expect_failure("stderr byte 0") { runner.compare(result, "") }
  end
  File.write(File.join(root, "01_control.cr"), wat.sub('(call $exit (i32.const 0))', ''))
  assert(runner.check(1)[1..4] == %w[ok ok FAIL FAIL], "trap after correct output fails")
  File.write(fake, "#!/bin/sh\nprintf broken > \"$8\"\n")
  assert(runner.check(1)[1..4] == %w[ok FAIL - -], "invalid binary stops before execution")
  File.write(fake, "#!/bin/sh\nexit 0\n")
  assert(runner.check(1)[1..4] == %w[FAIL - - -], "missing compiler output fails")
  File.write(fake, "#!/bin/sh\ntouch \"$0.called\"\nexit 1\n")
  File.delete(File.join(root, "01_control.out"))
  assert(runner.check(1)[1] == "FAIL", "missing expected output fails")
  assert(runner.check(2)[1] == "FAIL", "missing source fails")
  assert(!File.exist?("#{fake}.called"), "invalid inputs stop before the compiler")
  [[0], [17], []].each { |ids| expect_failure("expected rungs") { runner.run(ids) } }
  [["--compiler"], ["--compiler", fake, "--rung"], ["--compiler", fake, "--rung", "17"]].each do |args|
    expect_failure("exit 2") { Ladder.command(RbConfig.ruby, File.join(__dir__, "run_ladder.rb"), *args) }
  end
  expect_failure("timed out") { Ladder.command(RbConfig.ruby, "-e", "loop {}", seconds: 0.1) }
end
puts "Hand-written runner controls passed."
