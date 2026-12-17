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
        require "digest/md5"
        require "digest/sha1"
        require "io/prefix_suffix_buffer"
        require "http/server/handlers/static_file_handler"
        require "time"
        require "set"
        require "deque"
        require "channel"
        require "io/hexdump"
        require "io/multi_writer"
        require "json"
        require "log"
        require "yaml"
        CRYSTAL

      source = File.expand_path("../../src", __DIR__)
      list_of_relative_paths = %w(
        box.cr exception.cr indexable/access.cr static_array/storage.cr
        io/buffered/transfer.cr io/delimited.cr io/hexdump.cr io/multi_writer.cr
        json/lexer/io_based.cr time/instant.cr time/span.cr time/tz.cr uri/uri_parser.cr
        http/content.cr http/formdata/part.cr http/request.cr http/status.cr
        http/server/context.cr http/server/response.cr http/server/handlers/compress_handler.cr
        http/server/handlers/error_handler.cr http/web_socket/close_code.cr
        log/broadcast_backend.cr log/entry.cr log/io_backend.cr log/log.cr log/memory_backend.cr
        yaml/nodes.cr
        array/storage.cr enumerable/queries.cr hash/write.cr
        indexable/mutable/access.cr slice/storage.cr
        atomic/operations.cr crystal/pointer_linked_list/links.cr
        enum/operations.cr int/operations.cr io/reading.cr string/access.cr
        string/comparison.cr string/numeric_conversions.cr string/rendering.cr
        string/transformations.cr
        channel/delivery.cr char/operations.cr comparable/operators.cr deque/storage.cr
        io/memory/buffer.cr path/components.cr range/bounds.cr set/operations.cr
        string/builder/buffer.cr time/calendar.cr time/format/parser/fields.cr
        time/location/transitions.cr time/text.cr
        channel/select/timeout_action.cr digest/block_hash_compatibility.cr digest/finalization.cr
        digest/md5.cr digest/sha1.cr file/paths.cr float/double_precision.cr
        float/fast_float/bigint/arithmetic.cr float/fast_float/binary_format_float32.cr
        float/fast_float/binary_format_float64.cr float/fast_float/stackvec.cr
        float/single_precision.cr http/headers/fields.cr
        http/server/handlers/static_file_handler/requests.cr http/web_socket/client.cr
        io/prefix_suffix_buffer.cr json.cr json/builder/document.cr json/pull_parser/values.cr
        json/token.cr sync/lockable.cr system.cr time/format/formatter/fields.cr
        array/operations.cr hash/construction.cr hash/ordered_entries.cr primitives/identity.cr
        string_pool/entries.cr
        slice/sort/algorithms.cr
        crystal/hasher/values.cr io/error/construction.cr socket/stream.cr
        string/formatter/parsing.cr sync/mutex/ownership.cr yaml/nodes/operations.cr
        yaml/parse_context/anchors.cr
        pointer/appender.cr slice/sort/ordering.cr
      )
      files = list_of_relative_paths.map { |file| File.join(source, file) }
      command = [crystal, "tool", "strict", "--check", "--entry", entry] + files
      result = Process.capture_result(command, env: {"CRYSTAL_PATH" => source})
      result.should be_success
      result.output.should_not contain("not part of the program")
      report = result.output.gsub('\\', '/')
      list_of_relative_paths.each do |file|
        report.should contain("#{file}: unchanged")
      end
      result.output.should contain("strict-file warnings in the program: 0 before, 0 after")
    end
  end

  it "preserves the assigned type of HTTP fields and log backends" do
    with_tempfile("http_and_log_assignments.cr") do |entry|
      File.write(entry, <<-'CRYSTAL')
        require "http/request"
        require "http/server/response"
        require "log"

        def set_message(response : HTTP::Server::Response) : String
          response.status_message = "Custom status"
        end

        def set_query(request : HTTP::Request) : String
          request.query = "page=1"
        end

        def set_body(request : HTTP::Request, stream : IO::Memory) : IO::Memory
          request.body = stream
        end

        def set_backend(logger : Log, backend : Log::IOBackend) : Log::IOBackend
          logger.backend = backend
        end

        response = HTTP::Server::Response.new(IO::Memory.new)
        raise "status result" unless set_message(response) == "Custom status"
        raise "status state" unless response.status_message == "Custom status"
        request = HTTP::Request.new("POST", "/?page=0")
        raise "query result" unless set_query(request) == "page=1"
        raise "query state" unless request.query == "page=1"
        request.query = nil
        raise "query reset" unless request.query.nil?
        stream = IO::Memory.new
        raise "body result" unless stream.same?(set_body(request, stream))
        raise "body state" unless stream.same?(request.body)
        logger = Log.new("test", nil, :info)
        backend = Log::IOBackend.new(IO::Memory.new)
        raise "backend result" unless backend.same?(set_backend(logger, backend))
        raise "backend state" unless backend.same?(logger.backend)
        CRYSTAL
      source = File.expand_path("../../src", __DIR__)
      Process.capture_result(crystal, "run", entry, env: {"CRYSTAL_PATH" => source}).should be_success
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

  it "preserves the assigned subtype when the collection stores a union" do
    with_tempfile("assignment_results.cr") do |entry|
      File.write(entry, <<-'CRYSTAL')
        def store_header(headers : Hash(String, String | Array(String))) : String
          headers["language"] = "Crystal"
        end

        def store_item(list_of_values : Slice(String?)) : String
          list_of_values[0] = "Crystal"
        end

        headers = Hash(String, String | Array(String)).new
        raise "wrong header" unless store_header(headers) == "Crystal"
        slice = Slice(String?).new(1, nil)
        raise "wrong item" unless store_item(slice) == "Crystal"
        lists = Array(Array(Int32)?).new(1, nil)
        (lists[0] ||= [] of Int32) << 42
        raise "missing list" unless lists[0] == [42]
        CRYSTAL
      source = File.expand_path("../../src", __DIR__)
      Process.capture_result(crystal, "run", entry, env: {"CRYSTAL_PATH" => source}).should be_success
    end
  end

  it "accepts the largest UInt32 hash for a linear update and rejects overflow or omission" do
    with_tempfile("linear_update.cr") do |entry|
      source = File.expand_path("../../src", __DIR__)
      {", UInt32::MAX", ", 4_294_967_296_u64", ""}.each do |argument|
        File.write(entry, <<-CRYSTAL)
          class Hash(K, V)
            def exercise_linear_update
              update_linear_scan(1, 2#{argument})
            end
          end

          Hash(Int32, Int32).new.exercise_linear_update
          CRYSTAL
        result = Process.capture_result(crystal, "build", "--no-codegen", "--no-color", entry,
          env: {"CRYSTAL_PATH" => source})
        if argument == ", UInt32::MAX"
          result.should be_success
        else
          result.should be_failure
          result.error.should contain("update_linear_scan")
          if argument.empty?
            result.error.should contain("wrong number of arguments")
          else
            result.error.should contain("expected argument #3")
            result.error.should contain("to be UInt32, not UInt64")
          end
        end
      end
    end
  end

  {"peek_or_read_utf8", "peek_or_read_utf8_masked"}.each do |method|
    it "checks the UInt8 index of IO##{method}" do
      with_tempfile("utf8_lookahead.cr") do |entry|
        source = File.expand_path("../../src", __DIR__)
        {", UInt8::MAX", ", 256_i32", ""}.each do |argument|
          File.write(entry, <<-CRYSTAL)
            abstract class IO
              def exercise_lookahead
                #{method}(nil#{argument})
              end
            end

            IO::Memory.new.exercise_lookahead
            CRYSTAL
          result = Process.capture_result(crystal, "build", "--no-codegen", "--no-color", entry,
            env: {"CRYSTAL_PATH" => source})
          if argument == ", UInt8::MAX"
            result.should be_success
          else
            result.should be_failure
            result.error.should contain(method)
            if argument.empty?
              result.error.should contain("wrong number of arguments")
            else
              result.error.should contain("expected argument #2")
              result.error.should contain("to be UInt8, not Int32")
            end
          end
        end
      end
    end
  end

  {
    {"Pointer.malloc(1_u64)", "can't malloc pointer without type, use Pointer(Type).malloc(size)"},
    {"Pointer.malloc", "can't malloc pointer without type, use Pointer(Type).malloc(size)"},
    {"Pointer.new(0_u64)", "can't create pointer without type, use Pointer(Type).new(address)"},
    {"Pointer.null", "can't create pointer without type, use Pointer(Type).new(address)"},
  }.each do |call, diagnostic|
    it "reports the missing element type for #{call}" do
      with_tempfile("pointer_constructor.cr") do |entry|
        source = File.expand_path("../../src", __DIR__)
        File.write(entry, call)
        result = Process.capture_result(crystal, "build", "--no-codegen", "--no-color", entry,
          env: {"CRYSTAL_PATH" => source})
        result.should be_failure
        result.error.should contain(diagnostic)
      end
    end
  end

  # The size limits here exercise compiler contracts. Executing the synthetic
  # capacities would allocate gigabytes in the calling process.
  {
    {"class Deque(T)", "Deque(Int32).new", "resize_to_capacity", "Int32", "2_147_483_648_i64", "Int64"},
    {"class IO::Memory", "IO::Memory.new", "increase_capacity_by", "Int32", "2_147_483_648_i64", "Int64"},
    {"class IO::Memory", "IO::Memory.new", "resize_to_capacity", "Int32", "2_147_483_648_i64", "Int64"},
    {"class String::Builder", "String::Builder.new", "increase_capacity_by", "Int32", "2_147_483_648_i64", "Int64"},
    {"class String::Builder", "String::Builder.new", "calculate_new_capacity", "Int32", "2_147_483_648_i64", "Int64"},
    {"class String::Builder", "String::Builder.new", "resize_to_capacity", "Int32", "2_147_483_648_i64", "Int64"},
    {"struct Time::Format::Parser", %q(Time::Format::Parser.new("0")), "second_decimals", "UInt8", "256_i32", "Int32"},
  }.each do |declaration, receiver, method, restriction, overflow, actual|
    it "checks the #{restriction} boundary of #{declaration}##{method}" do
      source = File.expand_path("../../src", __DIR__)
      with_tempfile("checked_width.cr") do |entry|
        {"#{restriction}::MAX", overflow, ""}.each do |argument|
          File.write(entry, <<-CRYSTAL)
            require "time"
            require "deque"

            #{declaration}
              def exercise_width
                #{method}(#{argument})
              end
            end

            #{receiver}.exercise_width
            CRYSTAL
          result = Process.capture_result(crystal, "build", "--no-codegen", "--no-color", entry,
            env: {"CRYSTAL_PATH" => source})
          if argument == "#{restriction}::MAX"
            result.should be_success
          else
            result.should be_failure
            result.error.should contain(method)
            if argument.empty?
              result.error.should contain("wrong number of arguments")
            else
              result.error.should contain("expected argument #1")
              result.error.should contain("to be #{restriction}, not #{actual}")
            end
          end
        end
      end
    end
  end

  it "preserves non-nil assignment results in nilable atomics" do
    with_tempfile("atomic_results.cr") do |entry|
      File.write(entry, <<-'CRYSTAL')
        def write_text : String
          slot = Atomic(String?).new(nil)
          slot.set("current")
        end

        def write_local_text : String
          slot = Atomic(String?).new(nil)
          slot.lazy_set("local")
        end

        raise "wrong atomic result" unless write_text == "current"
        raise "wrong local result" unless write_local_text == "local"
        CRYSTAL
      source = File.expand_path("../../src", __DIR__)
      Process.capture_result(crystal, "run", entry, env: {"CRYSTAL_PATH" => source}).should be_success
    end
  end

  it "checks the Int32 position used to fill an IO::PrefixSuffixBuffer" do
    with_tempfile("prefix_suffix_position.cr") do |entry|
      source = File.expand_path("../../src", __DIR__)
      {", Int32::MAX", ", 2_147_483_648_i64", ""}.each do |argument|
        File.write(entry, <<-CRYSTAL)
          require "io/prefix_suffix_buffer"

          class IO::PrefixSuffixBuffer
            def exercise_position
              fill(@prefix, Bytes.new(0)#{argument})
            end
          end

          raise "unexpected copy" unless IO::PrefixSuffixBuffer.new(1).exercise_position == 0
          CRYSTAL
        result = Process.capture_result(crystal, "run", "--no-color", entry, env: {"CRYSTAL_PATH" => source})
        if argument == ", Int32::MAX"
          result.should be_success
        else
          result.should be_failure
          result.error.should contain("fill")
          if argument.empty?
            result.error.should contain("wrong number of arguments")
          else
            result.error.should contain("expected argument #3")
            result.error.should contain("to be Int32, not Int64")
          end
        end
      end
    end
  end

  it "checks byte counts at the target word limit without touching the pointed-to memory" do
    with_tempfile("count_bytes.cr") do |entry|
      source = File.expand_path("../../src", __DIR__)
      File.write(entry, <<-'CRYSTAL')
        struct Pointer(T)
          def count_bytes(count : Int)
            bytesize(count)
          end
        end

        bytes = Pointer(UInt8).null
        raise "zero" unless bytes.count_bytes(0_i8) == 0
        raise "width" unless Pointer(UInt16).null.count_bytes(3_u16) == 6
        {% if flag?(:bits64) %}
          raise "64-bit maximum" unless bytes.count_bytes(UInt64::MAX) == UInt64::MAX
          begin
            bytes.count_bytes(UInt64::MAX.to_u128 + 1_u128)
            raise "accepted overflow"
          rescue OverflowError
          end
        {% else %}
          raise "32-bit maximum" unless bytes.count_bytes(UInt32::MAX) == UInt32::MAX
          begin
            bytes.count_bytes(UInt32::MAX.to_u64 + 1_u64)
            raise "accepted overflow"
          rescue ex : ArgumentError
            raise ex unless ex.message == "Given count is bigger than UInt32::MAX"
          end
        {% end %}
        begin
          bytes.count_bytes(-1_i64)
          raise "accepted negative"
        rescue OverflowError
        end
        CRYSTAL
      Process.capture_result(crystal, "run", entry, env: {"CRYSTAL_PATH" => source}).should be_success
      {"1.5", ""}.each do |argument|
        File.write(entry, <<-CRYSTAL)
          struct Pointer(T)
            def exercise_count
              bytesize(#{argument})
            end
          end

          Pointer(UInt8).null.exercise_count
          CRYSTAL
        result = Process.capture_result(crystal, "build", "--no-color", "--no-codegen", entry,
          env: {"CRYSTAL_PATH" => source})
        result.should be_failure
        result.error.should contain("bytesize")
        result.error.should contain(argument.empty? ? "wrong number of arguments" : "to be Int, not Float64")
      end
    end
  end

  it "checks the capacity of a StringPool before allocating memory" do
    with_tempfile("pool_capacity.cr") do |entry|
      source = File.expand_path("../../src", __DIR__)
      {"Int32::MIN", "Int32::MAX", "", "-2_147_483_649_i64", "2_147_483_648_i64"}.each do |capacity|
        File.write(entry, <<-CRYSTAL)
          require "string_pool"

          StringPool.new(#{capacity})
          CRYSTAL
        result = Process.capture_result(crystal, "build", "--no-color", "--no-codegen", entry,
          env: {"CRYSTAL_PATH" => source})
        if capacity.ends_with?("_i64")
          result.should be_failure
          result.error.should contain("StringPool.new")
          result.error.should contain("to be Int32, not Int64")
        else
          result.should be_success
        end
      end
    end
  end

  it "checks every sort length, heap index, merge midpoint and depth at the declared limits" do
    with_tempfile("sort_limits.cr") do |entry|
      source = File.expand_path("../../src", __DIR__)
      signatures = {
        {"intro_sort!", %w(ptr Int32::MAX)},
        {"quick_sort_for_intro_sort!", %w(ptr Int32::MAX UInt8::MAX)},
        {"heap_sort!", %w(ptr Int32::MAX)},
        {"heapify!", %w(ptr Int32::MAX Int32::MAX)},
        {"center_median!", %w(ptr Int32::MAX)},
        {"partition_for_quick_sort!", %w(ptr Int32::MAX)},
        {"insertion_sort!", %w(ptr Int32::MAX)},
        {"merge!", %w(slice Int32::MAX ptr)},
      }
      valid = [] of String
      invalid = [] of Tuple(String, String, String)
      signatures.each do |method, parameters|
        {false, true}.each do |with_comparator|
          arguments = parameters.dup
          arguments << "compare" if with_comparator
          valid << "#{method}(#{arguments.join(", ")})"
          parameters.each_with_index do |parameter, index|
            next unless parameter.ends_with?("::MAX")
            outside = arguments.dup
            outside[index] = parameter == "UInt8::MAX" ? "256_u16" : "2_147_483_648_i64"
            invalid << {method, "#{method}(#{outside.join(", ")})", parameter == "UInt8::MAX" ? "UInt16" : "Int64"}
            missing = arguments.dup
            missing.delete_at(index)
            invalid << {method, "#{method}(#{missing.join(", ")})", ""}
          end
        end
      end

      # The compiler checks the largest arguments without executing any
      # memory access. The runtime client below uses real, bounded slices.
      compile = ->(calls : String) do
        File.write(entry, <<-CRYSTAL)
          struct Slice(T)
            def self.check_sort_arguments : Nil
              ptr = Pointer(T).null
              slice = Slice(T).empty
              compare = ->(a : T, b : T) { a <=> b }
              #{calls}
            end
          end
          Slice(Int32).check_sort_arguments
          CRYSTAL
        Process.capture_result(crystal, "build", "--no-color", "--no-codegen", entry,
          env: {"CRYSTAL_PATH" => source})
      end
      compile.call(valid.join("\n")).should be_success
      invalid.each do |method, call, wrong_type|
        result = compile.call(call)
        result.should be_failure
        result.error.should contain(method)
        result.error.should contain(wrong_type) unless wrong_type.empty?
      end
    end
  end

  it "selects the heap fallback at depth zero with either ordering" do
    with_tempfile("heap_fallback.cr") do |entry|
      source = File.expand_path("../../src", __DIR__)
      File.write(entry, <<-'CRYSTAL')
        struct Slice(T)
          def exercise_fallback : Nil
            Slice(T).quick_sort_for_intro_sort!(to_unsafe, size, 0_u8)
          end

          def exercise_fallback(&comp : T, T -> Int32) : Nil
            Slice(T).quick_sort_for_intro_sort!(to_unsafe, size, 0_u8, comp)
          end
        end

        {17, 18, 257}.each do |size|
          values = Slice(Int32).new(size) { |i| size - i - 1 }
          ascending = Array.new(size) { |i| i }
          values.exercise_fallback
          raise "ascending order" unless values.to_a == ascending
          values.exercise_fallback { |a, b| b <=> a }
          raise "descending order" unless values.to_a == ascending.reverse
        end
        CRYSTAL
      Process.capture_result(crystal, "run", entry, env: {"CRYSTAL_PATH" => source}).should be_success
    end
  end

  it "checks the signed type identifier used to resolve YAML aliases" do
    with_tempfile("alias_type_id.cr") do |entry|
      source = File.expand_path("../../src", __DIR__)
      {", Int32::MIN", ", Int32::MAX", ", -2_147_483_649_i64", ", 2_147_483_648_i64", ""}.each do |argument|
        File.write(entry, <<-CRYSTAL)
          require "yaml"

          class YAML::ParseContext
            def exercise_identifier
              node = YAML::Nodes::Scalar.new("scalar")
              read_alias_impl(node#{argument}, raise_on_alias: false)
            end
          end

          raise "unexpected alias" if YAML::ParseContext.new.exercise_identifier
          CRYSTAL
        result = Process.capture_result(crystal, "run", "--no-color", entry, env: {"CRYSTAL_PATH" => source})
        if argument.starts_with?(", Int32::")
          result.should be_success
        else
          result.should be_failure
          result.error.should contain("read_alias_impl")
          if argument.empty?
            result.error.should contain("expected_crystal_type_id")
          else
            result.error.should contain("to be Int32, not Int64")
          end
        end
      end
    end
  end

  it "keeps pointer and collection stores as precise as the assigned value" do
    with_tempfile("store_types.cr") do |entry|
      source = File.expand_path("../../src", __DIR__)
      File.write(entry, <<-'CRYSTAL')
        def direct(ptr : Pointer(String?)) : String
          ptr.value = "direct"
        end

        def indexed(ptr : Pointer(String?)) : String
          ptr[0_u16] = "indexed"
        end

        def array_store(items : Array(String?)) : String
          items.unsafe_put(0, "array")
        end

        def slice_store(items : Slice(String?)) : String
          items.unsafe_put(0, "slice")
        end

        def static_store(items : StaticArray(String?, 1)) : String
          items.unsafe_put(0, "static")
        end

        ptr = Pointer(String?).malloc(1, nil)
        raise "direct" unless direct(ptr) == "direct" && ptr.value == "direct"
        raise "indexed" unless indexed(ptr) == "indexed" && ptr.value == "indexed"
        items = Array(String?).new(1, nil)
        raise "array" unless array_store(items) == "array" && items[0] == "array"
        raise "slice" unless slice_store(ptr.to_slice(1)) == "slice" && ptr.value == "slice"
        raise "static" unless static_store(StaticArray(String?, 1).new(nil)) == "static"

        values = Pointer(String?).malloc(2, nil)
        appender = values.appender
        raise "size" unless appender.size == 0
        one : Pointer(String?) = appender << "header"
        raise "destination" unless one == values + 1
        raise "partial size" unless appender.size == 1
        last : Pointer(String?) = appender << nil
        raise "pointer" unless last == values + 2 && appender.pointer == last
        raise "complete size" unless appender.size == 2
        raise "slice" unless appender.to_slice == Slice["header", nil]
        CRYSTAL
      Process.capture_result(crystal, "run", entry, env: {"CRYSTAL_PATH" => source}).should be_success
    end
  end

  it "preserves the concrete socket returned by each kind of server" do
    with_tempfile("socket_types.cr") do |entry|
      source = File.expand_path("../../src", __DIR__)
      File.write(entry, <<-'CRYSTAL')
        require "socket"

        tcp = TCPServer.new("127.0.0.1", 0)
        client : TCPSocket = tcp.accept
        client.local_address.port
        optional_client : TCPSocket? = tcp.accept?
        optional_client.local_address.port if optional_client
        {% unless flag?(:win32) %}
          unix = UNIXServer.new("test.sock")
          peer : UNIXSocket = unix.accept
          peer.local_address
          optional_peer : UNIXSocket? = unix.accept?
          optional_peer.local_address if optional_peer
        {% end %}
        CRYSTAL
      Process.capture_result(crystal, "build", "--no-codegen", entry, env: {"CRYSTAL_PATH" => source}).should be_success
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
