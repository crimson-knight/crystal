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

  it "checks the portable strict library files together" do
    with_tempfile("library_client.cr") do |entry|
      File.write(entry, <<-CRYSTAL)
        require "http/server"
        require "http/client"
        require "http/web_socket"
        require "http/formdata"
        require "io/hexdump"
        require "io/multi_writer"
        require "json"
        require "log"
        require "yaml"
        CRYSTAL

      source = File.expand_path("../../src", __DIR__)
      files = %w(
        box.cr exception.cr indexable/access.cr static_array/storage.cr
        io/buffered/transfer.cr io/delimited.cr io/hexdump.cr io/multi_writer.cr
        json/lexer/io_based.cr time/instant.cr time/span.cr time/tz.cr uri/uri_parser.cr
        http/content.cr http/formdata/part.cr http/request.cr http/status.cr
        http/server/context.cr http/server/response.cr http/server/handlers/compress_handler.cr
        http/server/handlers/error_handler.cr http/web_socket/close_code.cr
        log/broadcast_backend.cr log/entry.cr log/io_backend.cr log/log.cr log/memory_backend.cr
        yaml/nodes.cr
      ).map { |file| File.join(source, file) }
      command = [crystal, "tool", "strict", "--check", "--entry", entry] + files
      result = Process.capture_result(command, env: {"CRYSTAL_PATH" => source})
      result.should be_success
      result.output.should_not contain("not part of the program")
      result.output.should contain("strict-file warnings in the program: 0 before, 0 after")
    end
  end

  it "preserves custom status messages and restores the default before closing a response" do
    with_tempfile("status_message.cr") do |entry|
      File.write(entry, <<-'CRYSTAL')
        require "http/server/response"
        io = IO::Memory.new
        response = HTTP::Server::Response.new(io)
        response.status = :not_found
        response.status_message = "Custom status"
        raise "custom message lost" unless response.status_message == "Custom status"
        response.status_message = nil
        raise "default message lost" unless response.status_message == "Not Found"
        response.close
        raise "wrong response" unless io.to_s == "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n"
        begin
          response.status_message = nil
          raise "accepted a change after close"
        rescue ex : IO::Error
          raise ex unless ex.message == "Closed stream"
        end
        CRYSTAL
      source = File.expand_path("../../src", __DIR__)
      Process.capture_result(crystal, "run", entry, env: {"CRYSTAL_PATH" => source}).should be_success
    end
  end

  # Compile only. Parsing at a synthetic offset would read beyond the input.
  {
    {"URI::Parser#from_input", "wrong number of arguments", <<-'CRYSTAL'},
      require "uri"
      struct URI::Parser
        def exercise
          from_input(INDEX)
        end
      end
      URI::Parser.new("/").exercise
      CRYSTAL
    {"HTTP::Request.parse_request_line", "not IO::Memory", <<-'CRYSTAL'},
      require "http/request"
      class HTTP::Request
        def self.exercise
          parse_request_line(IO::Memory.new, INDEX)
        end
      end
      HTTP::Request.exercise
      CRYSTAL
    {"Crystal::DWARF::Reader.new", "not Pointer(UInt8)", <<-'CRYSTAL'},
      require "crystal/dwarf/reader"
      Crystal::DWARF::Reader.new(Pointer(UInt8).null, INDEX)
      CRYSTAL
    {"Time::TZLocation.new std_index", "wrong number of arguments", <<-'CRYSTAL'},
      class Time::TZLocation
        def self.exercise
          rule = Time::TZ::Julian0.new(0, 0)
          new("zone", [] of Time::Location::Zone, "UTC", INDEX, 0, rule, rule)
        end
      end
      Time::TZLocation.exercise
      CRYSTAL
    {"Time::TZLocation.new dst_index", "wrong number of arguments", <<-'CRYSTAL'},
      class Time::TZLocation
        def self.exercise
          rule = Time::TZ::Julian0.new(0, 0)
          new("zone", [] of Time::Location::Zone, "UTC", 0, INDEX, rule, rule)
        end
      end
      Time::TZLocation.exercise
      CRYSTAL
  }.each do |parameter, missing_error, program|
    it "checks the Int32 boundary for #{parameter}" do
      source = File.expand_path("../../src", __DIR__)
      with_tempfile("index_limit.cr") do |entry|
        {"Int32::MAX", "2_147_483_648_i64", ""}.each do |index|
          expression = index.empty? ? program.sub(", INDEX", "").sub("(INDEX)", "()") : program.sub("INDEX", index)
          File.write(entry, expression)
          result = Process.capture_result(crystal, "build", "--no-codegen", "--no-color", entry,
            env: {"CRYSTAL_PATH" => source})
          if index == "Int32::MAX"
            result.should be_success
          else
            result.should be_failure
            result.error.should contain(index.empty? ? missing_error : "to be Int32, not Int64")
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
