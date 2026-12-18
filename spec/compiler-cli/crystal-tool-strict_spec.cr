require "./spec_helper"

describe "`crystal tool strict`" do
  it "types the six Exception methods once in an ordinary program" do
    with_tempfile("exception_client.cr") do |entry|
      File.write(entry, "ArgumentError.new(nil).inspect_with_backtrace")
      source = File.expand_path("../../src", __DIR__)
      result = Process.capture_result(crystal, "tool", "strict", "--check", "--entry", entry,
        File.join(source, "exception.cr"), env: {"CRYSTAL_PATH" => source})
      result.should be_success
      result.output.should contain("exception.cr: unchanged")
      result.output.should contain("strict-file warnings in the program: 0 before, 0 after")
      result.output.should contain("methods of these files typed once: 6 before, 6 after")
    end
  end

  it "rejects non-string messages and a missing NotImplementedError item" do
    with_tempfile("exception_arguments.cr") do |entry|
      source = File.expand_path("../../src", __DIR__)
      %w(IndexError ArgumentError TypeCastError InvalidByteSequenceError DivisionByZeroError OverflowError NilAssertionError NotImplementedError).each do |error_type|
        missing_item = error_type == "NotImplementedError"
        File.write(entry, missing_item ? "NotImplementedError.new" : "#{error_type}.new(1)")
        result = Process.capture_result(crystal, "build", "--no-codegen", "--no-color", entry,
          env: {"CRYSTAL_PATH" => source})
        result.should be_failure
        if missing_item
          result.error.should contain("wrong number of arguments for 'NotImplementedError.new' (given 0, expected 1)")
        else
          result.error.should contain("expected argument #1 to '#{error_type}.new' to be (String | Nil), not Int32")
        end
      end
    end
  end

  it "converts a file and exits 0; a second run with --check finds nothing" do
    with_tempfile("tool_strict_cli.cr") do |path|
      File.write(path, <<-CRYSTAL)
        def twice(value)
          value
        end

        twice(1)
        CRYSTAL

      Process.capture_result(crystal, "tool", "strict", "--prelude", "empty", path)
        .should(be_success)
        .output.should(contain "1 methods typed")
      File.read(path).should eq("# crystal: strict\ndef twice(value : Int32) : Int32\n  value\nend\n\ntwice(1)\n")

      Process.capture_result(crystal, "tool", "strict", "--prelude", "empty", "--check", path)
        .should(be_success)
        .output.should(contain "unchanged")
    end
  end

  it "exits 1 with --check when a file would change" do
    with_tempfile("tool_strict_cli_check.cr") do |path|
      source = "def twice(value)\n  value\nend\n\ntwice(1)\n"
      File.write(path, source)

      result = Process.capture_result(crystal, "tool", "strict", "--prelude", "empty", "--check", path)
      result.status.exit_code.should eq(1)
      File.read(path).should eq(source)
    end
  end
end
