require "./spec_helper"

describe "`crystal tool strict`" do
  it "keeps the strict standard library files warning-free in an ordinary program" do
    with_tempfile("ordinary_client.cr") do |entry|
      File.write(entry, <<-CRYSTAL)
        require "http/server/request_processor"
        require "io/sized"
        require "json"
        CRYSTAL
      source = File.expand_path("../../src", __DIR__)
      result = Process.capture_result(crystal, "tool", "strict", "--check", "--entry", entry,
        File.join(source, "http/server/request_processor.cr"),
        File.join(source, "io/sized.cr"),
        File.join(source, "json/lexer/string_based.cr"),
        env: {"CRYSTAL_PATH" => source})

      result.should be_success
      result.output.should_not contain("not part of the program")
      result.output.should contain("strict-file warnings in the program: 0 before, 0 after")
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
