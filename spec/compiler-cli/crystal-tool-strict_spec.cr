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
        File.join(source, "hash/storage.cr"),
        File.join(source, "pointer/memory.cr"),
        File.join(source, "primitives/pointer.cr"),
        File.join(source, "array/buffer.cr"),
        File.join(source, "json/lexer/string_based.cr"),
        env: {"CRYSTAL_PATH" => source})

      result.should be_success
      result.output.should_not contain("not part of the program")
      result.output.should contain("strict-file warnings in the program: 0 before, 0 after")
    end
  end

  # Compile only. The largest representable index tests the signature.
  # Dereferencing it would require an allocation larger than the test budget.
  {
    {"Hash(K, V)", "delete_index", "", "Int32"},
    {"Hash(K, V)", "get_entry", "", "Int32"},
    {"Hash(K, V)", "set_entry", ", Entry(K, V).new(1_u32, 1, 2)", "Int32"},
    {"Hash(K, V)", "index_for_entry_index", "", "Int32"},
    {"Hash(K, V)", "delete_entry", "", "Int32"},
    {"Hash(K, V)", "delete_entry_and_update_counts", "", "Int32"},
    {"Hash(K, V)", "malloc_entries", "", "Int32"},
    {"Hash(K, V)", "realloc_entries", "", "Int32"},
    {"Hash(K, V)", "add_entry_and_increment_size", ", 1, 2", "UInt32"},
    {"Hash(K, V)", "fit_in_indices", "", "UInt32"},
    {"Array(T)", "resize_to_capacity", "", "Int32"},
    {"Array(T)", "resize_to_capacity_for_unshift", "", "Int32"},
  }.each do |owner, method, arguments, restriction|
    it "checks the #{restriction} boundary of #{owner}##{method}" do
      source = File.expand_path("../../src", __DIR__)
      receiver = owner == "Array(T)" ? "Array(Int32)" : "Hash(Int32, Int32)"
      with_tempfile("storage_boundary.cr") do |entry|
        {"#{restriction}::MAX", "#{restriction}::MAX.to_i64 + 1", ""}.each do |index|
          inputs = index.empty? ? "" : index + arguments
          File.write(entry, <<-CRYSTAL)
            class #{owner}
              def exercise_storage
                #{method}(#{inputs})
              end
            end

            #{receiver}.new.exercise_storage
            CRYSTAL
          result = Process.capture_result(crystal, "build", "--no-codegen", "--no-color", entry,
            env: {"CRYSTAL_PATH" => source})
          if index.empty?
            result.should be_failure
            result.error.should contain("wrong number of arguments")
            result.error.should contain(method)
          elsif index == "#{restriction}::MAX"
            result.should be_success
          else
            result.should be_failure
            result.error.should contain("expected argument #1")
            result.error.should contain(method)
            result.error.should contain("to be #{restriction}, not Int64")
          end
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
