require "./spec_helper"

private def run_boundary_specs(fixture : String, examples : UInt8) : String
  with_tempfile("edges.cr", "edges_spec.cr") do |source, output|
    File.write(source, fixture)
    capture_result_within([crystal, "tool", "bounds-specs", source, "-o", output]).should be_success
    run = capture_result_within([crystal, "spec", output, "--no-color", "--verbose"])
    run.should(be_success).output.should contain("#{examples} examples, 0 failures, 0 errors, 0 pending")
    run.output
  end
end

# Checks that each command refuses a declaration before the tool writes a spec.
private def expect_default_refusal(fixture : String, message : String) : Nil
  with_tempfile("named.cr", "named_spec.cr", "named_docs") do |source, output, docs|
    File.write(source, fixture)
    {
      [crystal, "build", "--no-codegen", "--no-color", source],
      [crystal, "docs", "--no-color", "--project-name=Named", "--project-version=1", "-o", docs, source],
      [crystal, "tool", "bounds-specs", source, "-o", output],
    }.each do |args|
      capture_result_within(args).should(be_failure(1)).error.should contain(message)
      File.exists?(output).should be_false
    end
  end
end

describe "crystal tool bounds-specs" do
  describe "#run" do
    it "advertises the tool" do
      Process.capture_result(crystal, "tool", "--help").should(be_success).output.should contain("bounds-specs")
    end

    it "explains the two output choices" do
      help = Process.capture_result(crystal, "tool", "bounds-specs", "--help").should(be_success).output
      Process.capture_result(crystal, "tool", "bounds-specs", "-h").should(be_success).output.should eq(help)
      help.should contain("FILE [-o FILE_spec.cr] [--openapi FILE.json]")
      help.should contain("Specify at least one of -o or --openapi")
    end

    context "at the boundary" do
      it "accepts an export without a spec destination" do
        with_tempfile("export.cr", "export.json") do |source, schema|
          File.write(source, "@[Bounds(count: 1..1)]\ndef read(count : Int32)\nend")
          Process.capture_result(crystal, "tool", "bounds-specs", source, "--openapi", schema).should be_success
          File.read(schema).should contain(%("minimum": 1))
        end
      end
    end

    context "just past the boundary" do
      it "refuses unknown options and missing option arguments" do
        {"--other" => "Invalid option", "-o" => "Missing option", "--output" => "Missing option", "--openapi" => "Missing option"}.each do |flag, message|
          result = capture_result_within([crystal, "tool", "bounds-specs", flag])
          result.should(be_failure(1)).error.should contain("#{message}: #{flag}")
        end
      end

      it "preflights both destinations and preserves existing entries" do
        with_tempfile("input file.cr", "first_spec.cr", "second.json", "absent") do |source, output, schema, missing|
          args = [crystal, "tool", "bounds-specs", source]
          capture_result_within(args + ["-o", output]).should(be_failure(1)).error.should contain("expected a Crystal source file:")
          File.write(source, "@[Bounds(value: :non_nil)]\ndef read_value(value : Bool)\nend")
          {
            ["-o", output, "--output", schema]                  => "only one spec destination",
            ["--openapi", output, "--openapi", schema]          => "only one schema destination",
            ["-o", output, "--openapi", "#{missing}/file.json"] => "missing output directory",
            ["-o", output, "--openapi", " "]                    => "expected an output path",
          }.each do |flags, reason|
            capture_result_within(args + flags).should(be_failure(1)).error.should contain(reason)
            File.exists?(output).should be_false
            File.exists?(schema).should be_false
          end
          File.write(schema, "keep")
          capture_result_within(args + ["-o", output, "--openapi=#{schema}"]).should(be_failure(1)).error.should contain("output already exists")
          File.exists?(output).should be_false
          File.read(schema).should eq("keep")
          capture_result_within(args + ["--output", output]).should be_success
          File.read(output).should contain(%(require "./input file.cr"))
        end
      end

      it "leaves both outputs absent on a schema failure after spec rendering" do
        with_tempfile("letter.cr", "letter_spec.cr", "letter.json") do |source, output, schema|
          File.write(source, "@[Bounds(letter: :non_nil)]\ndef letter_choice(letter : Char)\nend")
          result = capture_result_within([crystal, "tool", "bounds-specs", source, "-o", output, "--openapi=#{schema}"])
          result.should(be_failure(1)).error.should contain("cannot derive a scalar schema for Char")
          File.exists?(output).should be_false
          File.exists?(schema).should be_false
        end
      end

      it "refuses two sources before writing either output" do
        with_tempfile("one.cr", "two.cr", "two_spec.cr", "two.json") do |first, second, output, schema|
          File.write(first, "@[Bounds(x: 1..1)]\ndef one(x : Int32)\nend")
          File.write(second, "@[Bounds(x: 1..1)]\ndef two(x : Int32)\nend")
          result = capture_result_within([crystal, "tool", "bounds-specs", first, second, "-o", output, "--openapi", schema])
          result.should(be_failure(1)).error.should eq("Error: expected one Crystal source file\n")
          File.exists?(output).should be_false
          File.exists?(schema).should be_false
        end
      end

      it "refuses two paths that expand to the same destination before writing" do
        with_tempfile("same.cr", "same_spec.cr") do |source, output|
          File.write(source, "@[Bounds(x: 1..1)]\ndef same(x : Int32)\nend")
          equivalent = "#{File.dirname(output)}/./#{File.basename(output)}"
          result = capture_result_within([crystal, "tool", "bounds-specs", source, "-o", output, "--openapi", equivalent])
          result.should(be_failure(1)).error.should eq("Error: choose distinct outputs\n")
          File.exists?(output).should be_false
        end
      end

      it "refuses a missing source" do
        result = Process.capture_result(crystal, "tool", "bounds-specs")
        result.status.success?.should be_false
        result.should(be_failure).error.should contain("expected one Crystal source file")
      end
    end
  end

  it "executes both Int128 extremes, an Int128 enum nonmember and UInt64::MAX" do
    run = run_boundary_specs(<<-CRYSTAL, 15_u8)
      @[Bounds(number: #{Int128::MIN}_i128..#{Int128::MAX}_i128, returns: #{Int128::MIN}_i128..#{Int128::MAX}_i128)]
      def wide(number : Int128) : Int128
        number
      end

      @[Bounds(choice: [#{Int128::MAX}_i128])]
      def select_one(choice : Int128)
        raise ArgumentError.new("Invalid choice") unless choice == Int128::MAX
      end

      @[Bounds(limit: #{UInt64::MAX}_u64..#{UInt64::MAX}_u64)]
      def maximum(limit : UInt64)
        raise ArgumentError.new("Invalid limit") unless limit == UInt64::MAX
      end
      CRYSTAL
    run.should contain("accepts number = #{Int128::MIN}_i128")
    run.should contain("accepts number = #{Int128::MAX}_i128")
    # The one neighbor of the listed value that an Int128 holds.
    run.should contain("accepts choice = #{Int128::MAX}_i128")
    run.should contain("refuses choice = #{Int128::MAX - 1}_i128")
    run.should contain("accepts limit = #{UInt64::MAX}_u64")
    run.should contain("refuses limit = #{UInt64::MAX - 1}_u64")
  end

  it "executes calls and compiler probes with quoted external names" do
    run = run_boundary_specs(<<-'CRYSTAL', 12_u8)
      @[Bounds(count: 1..1, size: 2..2)]
      def read_items("item-count" count : Int32, "item\"size" size : Int32)
        raise ArgumentError.new("Invalid count") unless count == 1
        raise ArgumentError.new("Invalid size") unless size == 2
      end
      CRYSTAL
    run.should contain("refuses missing count")
    run.should contain("refuses the wrong type for size")
  end

  it "checks only the result when a String parameter is named returns" do
    run = run_boundary_specs(<<-CRYSTAL, 1_u8)
      @[Bounds(returns: 1..3)]
      def measured_size(returns : String) : Int32
        returns.size
      end
      CRYSTAL
    run.should contain("checks the return value")
    run.should_not contain("refuses")
  end

  it "accepts only nil for a required Nil parameter" do
    run = run_boundary_specs(<<-CRYSTAL, 3_u8)
      @[Bounds(value: :nilable)]
      def only_nil(value : Nil)
      end
      CRYSTAL
    run.should contain("accepts value = nil")
    run.should contain("refuses the wrong type for value")
    run.should contain("refuses missing value")
  end

  it "executes both neighbors of the signed 64-bit range for abstract Int" do
    run = run_boundary_specs(<<-CRYSTAL, 7_u8)
      @[Bounds(value: #{Int64::MIN}_i64..#{Int64::MAX}_i64)]
      def signed_window(value : Int)
        raise ArgumentError.new("Invalid value") unless Int64::MIN <= value <= Int64::MAX
      end
      CRYSTAL
    run.should contain("accepts value = #{Int64::MIN}_i64")
    run.should contain("accepts value = #{Int64::MAX}_i64")
    run.should contain("refuses value = -9223372036854775809_i128")
    run.should contain("refuses value = 9223372036854775808_u64")
  end

  it "executes abstract Int extrema and a UInt128 neighbor across the signed 128-bit limit" do
    run = run_boundary_specs(<<-CRYSTAL, 11_u8)
      @[Bounds(value: #{Int128::MIN}_i128..#{UInt128::MAX}_u128, returns: #{Int128::MIN}_i128..#{UInt128::MAX}_u128)]
      def widest(value : Int) : Int
        value
      end

      @[Bounds(high: #{Int128::MAX}_u128..#{Int128::MAX}_u128)]
      def unsigned_window(high : UInt128)
        raise ArgumentError.new("Invalid high") unless high == Int128::MAX
      end
      CRYSTAL
    run.should contain("accepts value = #{UInt128::MAX}_u128")
    run.should contain("accepts value = #{Int128::MIN}_i128")
    run.should contain("refuses high = 170141183460469231731687303715884105728_u128")
  end

  it "executes nullable fixtures with a bound, without one and on a return-only method" do
    run = run_boundary_specs(<<-CRYSTAL, 7_u8)
      alias Label = String?
      @[Bounds(count: 1..1)]
      def labeled(count : Int32?, label : Label, flag : Bool | Nil)
        raise "fixture" unless label.nil? && flag.nil?
        raise ArgumentError.new("Invalid count") unless count.nil? || count == 1
      end

      @[Bounds(returns: [true])]
      def empty_label(label : String?, key : Int32 | String | Nil) : Bool
        label.nil? && key.nil?
      end
      CRYSTAL
    run.should contain("accepts count = nil")
    run.should contain("checks the return value")
  end

  it "refuses ambiguous probes for local, annotated and inherited overloads" do
    [
      "def select_edge(value : Bool)\nend",
      "@[Bounds(value: :nilable)]\ndef select_edge(value : Nil)\nend",
      "def select_edge\nend",
    ].each do |competitor|
      with_tempfile("overload.cr", "overload_spec.cr") do |source, output|
        File.write(source, "#{competitor}\n@[Bounds(value: 1..2)]\ndef select_edge(value : Int32)\nend")
        result = capture_result_within([crystal, "tool", "bounds-specs", source, "-o", output])
        result.should(be_failure(1)).error.should contain("ambiguous overloaded specs for ::select_edge")
        File.exists?(output).should be_false
      end
    end
    with_tempfile("inherited.cr", "inherited_spec.cr") do |source, output|
      File.write(source, <<-CRYSTAL)
        class Parent
          def read(value : Bool)
          end
        end
        class Child < Parent
          @[Bounds(value: 1..2)]
          def read(value : Int32)
          end
        end
        CRYSTAL
      result = capture_result_within([crystal, "tool", "bounds-specs", source, "-o", output])
      result.should(be_failure(1)).error.should contain("ambiguous overloaded specs for Child#read")
      File.exists?(output).should be_false
    end
  end

  it "catches an unrelated ArgumentError and a longer message containing the expected reason" do
    with_tempfile("reason.cr", "reason_spec.cr") do |source, output|
      fixture = <<-'CRYSTAL'
        @[Bounds(month: {1..12, "Month \"out of range\""})]
        def calendar(month : Int32)
          raise ArgumentError.new("Month \"out of range\"") unless 1 <= month <= 12
        end
        CRYSTAL
      File.write(source, fixture)
      capture_result_within([crystal, "tool", "bounds-specs", source, "--output=#{output}"]).should be_success
      args = [crystal, "spec", output, "--no-color", "-e", "refuses month ="]
      capture_result_within(args).should(be_success).output.should contain("2 examples, 0 failures")
      ["Invalid year", "Month \\\"out of range\\\" today"].each do |reason|
        File.write(source, fixture.gsub(%(ArgumentError.new("Month \\"out of range\\"")), %(ArgumentError.new("#{reason}"))))
        run = capture_result_within(args)
        run.should(be_failure(1)).output.should contain("2 examples, 2 failures")
        run.output.should contain("refuses month = 0")
        run.output.should contain("refuses month = 13")
      end
    end
  end

  it "runs the real Time contracts with both exact field messages" do
    with_tempfile("time_edges_spec.cr") do |output|
      source = File.expand_path("../../src/time.cr", __DIR__)
      capture_result_within([crystal, "tool", "bounds-specs", source, "-o", output]).should be_success
      generated = File.read(output)
      generated.should contain(%(Time.days_in_month(year: 1, month: 13) }.message.should eq("Invalid month")))
      generated.should contain(%(Time.days_in_month(year: 0, month: 1) }.message.should eq("Invalid year")))
      run = capture_result_within([crystal, "spec", output, "--no-color"], limit: 3.minutes)
      run.should(be_success).output.should contain("28 examples, 0 failures, 0 errors, 0 pending")
    end
  end

  it "executes instance, class, predicate and default calls with scalar fixtures" do
    run = run_boundary_specs(<<-'CRYSTAL', 12_u8)
      class SampleEdges
        @[Bounds(returns: [true])]
        def fixtures?(tiny : Int8, small : Int16, regular : Int32, large : Int64, largest : Int128,
                      byte : UInt8, short : UInt16, word : UInt32, long : UInt64, huge : UInt128,
                      integer : Int, single : Float32, double : Float64, letter : Char, tag : Symbol, flag : Bool, text : String, empty : Nil) : Bool
          letter == 'x' && tag == :x && !flag && text == "x" && empty.nil?
        end

        @[Bounds(mode: {["open"], "Unsupported mode"}, returns: :nilable)]
        def self.open?("operation mode" mode : String? = nil) : Bool?
          raise ArgumentError.new("Unsupported mode") unless mode.nil? || mode == "open"
          true unless mode.nil?
        end

        @[Bounds(entries: 0..1, returns: 0..1)]
        def self.entries(entries : Array(String?)?) : Array(String?)?
          raise ArgumentError.new("Invalid entries") if entries && entries.size > 1
          entries
        end
      end
      CRYSTAL
    run.should contain("checks the return value")
    run.should contain("uses the default for mode")
    run.should contain("accepts entries = nil")
  end

  it "executes floating-point neighbors and an exhaustive Boolean enumeration" do
    run = run_boundary_specs(<<-CRYSTAL, 19_u8)
      @[Bounds(single: 0.5..0.5, double: 1.0..1.0, flag: [true, false])]
      def numeric_edges(single : Float32, double : Float64, flag : Bool)
        raise ArgumentError.new("Invalid single") unless single == 0.5_f32
        raise ArgumentError.new("Invalid double") unless double == 1.0
      end
      CRYSTAL
    run.should contain("refuses single = Float32.new(")
    run.should contain("refuses double = #{1.0.next_float}")
    run.should contain("accepts flag = false")
  end

  it "runs the generated cases and catches an implementation accepting the next value" do
    with_tempfile("bounded.cr", "bounded_spec.cr", "bounded.json") do |source, output, schema|
      fixture = <<-CRYSTAL
        @[Bounds(count: 1..2, returns: 2..4)]
        def double_count(count : Int32) : Int32
          raise ArgumentError.new("Invalid count") unless 1 <= count <= 2
          count * 2
        end
        CRYSTAL
      File.write(source, fixture)
      capture_result_within([crystal, "tool", "bounds-specs", source, "-o", output, "--openapi", schema]).should be_success
      File.read(schema).should contain(%("maximum": 2))
      File.read(output).should_not contain("Time.days_in_year")

      run = [crystal, "spec", output, "--no-color"]
      capture_result_within(run).should(be_success).output.should contain("7 examples, 0 failures")

      File.write(source, fixture.gsub("count <= 2", "count <= 3"))
      capture_result_within(run).should(be_failure).output.should contain("refuses count = 3")

      File.write(source, fixture.gsub("count * 2", "count * 3"))
      capture_result_within(run).should(be_failure).output.should contain("accepts count = 2")
    end
  end

  it "refuses an empty selection, a missing destination and an existing output" do
    with_tempfile("plain.cr", "plain_spec.cr") do |source, output|
      File.write(source, "def plain\nend\n")
      args = [crystal, "tool", "bounds-specs", source]
      capture_result_within(args).should(be_failure).error.should contain("specify -o or --openapi")
      args.concat(["-o", output])
      capture_result_within(args).should(be_failure).error.should contain("no @[Bounds] methods")
      File.exists?(output).should be_false

      File.write(output, "keep")
      capture_result_within(args).should(be_failure).error.should contain("output already exists")
      File.read(output).should eq("keep")
    end
  end

  it "resolves a source alias and protects a dangling output link" do
    with_tempfile("original.cr", "alias.cr", "alias_spec.cr", "missing.json", "link.json") do |source, link, output, missing, dangling|
      File.write(source, "@[Bounds(value: :non_nil)]\ndef original(value : Bool)\nend")
      File.symlink(source, link)
      File.symlink(missing, dangling)
      args = [crystal, "tool", "bounds-specs", link, "-o", output]
      capture_result_within(args + ["--openapi", dangling]).should(be_failure(1)).error.should contain("output already exists")
      File.symlink?(dangling).should be_true
      File.exists?(missing).should be_false
      File.exists?(output).should be_false
      capture_result_within(args).should be_success
      File.read(output).should contain(%(require "./original.cr"))
    end
  end

  it "executes generated specs for constant limits" do
    run = run_boundary_specs(<<-'CRYSTAL', 14_u8)
      private TOP_LEVEL = 3

      class Limits
        private MIN_BYTESIZE = 4_096_u32
        private MAX_BYTESIZE = MIN_BYTESIZE * 256

        @[Bounds(size: MIN_BYTESIZE..MAX_BYTESIZE, returns: MIN_BYTESIZE..MAX_BYTESIZE)]
        def self.size(size : UInt32) : UInt32
          raise ArgumentError.new("Invalid size") unless MIN_BYTESIZE <= size <= MAX_BYTESIZE
          size
        end

        @[Bounds(level: 1..TOP_LEVEL)]
        def self.level(level : Int8)
          raise ArgumentError.new("Invalid level") unless 1 <= level <= TOP_LEVEL
        end
      end
      CRYSTAL
    run.should contain("accepts size = UInt32.new(1048576)")
    run.should contain("refuses size = UInt32.new(4095)")
    run.should contain("refuses size = UInt32.new(1048577)")
    run.should contain("refuses level = Int8.new(4)")
  end

  it "checks the named exception class at both neighbors" do
    with_tempfile("config.cr", "config_spec.cr") do |source, output|
      fixture = <<-'CRYSTAL'
        module Settings
          class ConfigurationError < Exception
          end

          class PortError < ConfigurationError
          end

          @[Bounds(port: {1..65_535, ConfigurationError, "server.port must be between 1 and 65535, got %{value}"})]
          def self.port_within_range(port : Int64) : Int32
            unless 1 <= port <= 65_535
              raise ConfigurationError.new("server.port must be between 1 and 65535, got #{port}")
            end
            port.to_i32
          end
        end
        CRYSTAL
      File.write(source, fixture)
      capture_result_within([crystal, "tool", "bounds-specs", source, "-o", output]).should be_success
      File.read(output).should contain("expect_raises(::Settings::ConfigurationError) { Settings.port_within_range(port: refused) }")
      args = [crystal, "spec", output, "--no-color", "-e", "refuses port ="]
      capture_result_within(args).should(be_success).output.should contain("2 examples, 0 failures")
      File.write(source, fixture.sub("raise ConfigurationError.new", "raise PortError.new"))
      capture_result_within(args).should(be_success).output.should contain("2 examples, 0 failures")
      {"raise ArgumentError.new", "raise Exception.new"}.each do |replacement|
        File.write(source, fixture.sub("raise ConfigurationError.new", replacement))
        capture_result_within(args).should(be_failure(1)).output.should contain("2 examples, 2 failures")
      end
      File.write(source, fixture.sub("got \#{port}", "got \#{port}."))
      capture_result_within(args).should(be_failure(1)).output.should contain("2 examples, 2 failures")
    end
  end

  it "fills the refused value for each kind" do
    run = run_boundary_specs(<<-'CRYSTAL', 49_u8)
      @[Bounds(big: {1_u64..18446744073709551614_u64, "big %{value}"})]
      def big(big : UInt64)
        raise ArgumentError.new("big #{big}") unless 1 <= big <= 18446744073709551614_u64
      end

      @[Bounds(wide: {0..UPPER, "wide %{value}"})]
      def wide(wide : Int)
        raise ArgumentError.new("wide #{wide}") unless 0 <= wide <= UPPER
      end

      UPPER = Int128::MAX

      @[Bounds(single: {0.5..1.5, "single %{value}"})]
      def single(single : Float32)
        raise ArgumentError.new("single #{single}") unless 0.5 <= single <= 1.5
      end

      @[Bounds(double: {0.25..0.5, "double %{value}"})]
      def double(double : Float64)
        raise ArgumentError.new("double #{double}") unless 0.25 <= double <= 0.5
      end

      @[Bounds(name: {["a", ""], "name %{value}"})]
      def name_choice(name : String)
        raise ArgumentError.new("name #{name}") unless name.in?("a", "")
      end

      @[Bounds(text: {0..3, "text %{value}"})]
      def text(text : String)
        raise ArgumentError.new("text #{text}") unless text.size <= 3
      end

      @[Bounds(items: {1..2, "items %{value}"})]
      def items(items : Array(Int32))
        raise ArgumentError.new("items #{items}") unless 1 <= items.size <= 2
      end
      CRYSTAL
    run.should contain("refuses big = 0_u64")
    run.should contain("refuses big = #{UInt64::MAX}_u64")
    run.should contain("refuses wide = -1")
    run.should contain("refuses wide = 170141183460469231731687303715884105728_u128")
    run.should contain("refuses single = Float32.new(#{0.5_f32.prev_float.to_f64})")
    run.should contain("refuses double = #{0.5.next_float}")
    run.should contain(%(refuses name = "x"))
    run.should contain(%(refuses text = "é" * 4))
    run.should contain("refuses items = Array(Int32).new(0, Int32.new(0))")
  end

  it "keeps interpolation-like text literal" do
    run = run_boundary_specs(<<-'CRYSTAL', 7_u8)
      @[Bounds(count: {1..2, "say \"hi\" \\ \#{count} %%{value} 100%% got %{value}"})]
      def quoted(count : Int32)
        raise ArgumentError.new("say \"hi\" \\ \#{count} %{value} 100% got #{count}") unless 1 <= count <= 2
      end
      CRYSTAL
    run.should contain("refuses count = 0")
    run.should contain("refuses count = 3")
  end

  it "catches a message that reports the wrong value" do
    with_tempfile("port.cr", "port_spec.cr") do |source, output|
      fixture = <<-'CRYSTAL'
        @[Bounds(port: {1..65_535, "got %{value}"})]
        def listen(port : Int32)
          raise ArgumentError.new("got #{port}") unless 1 <= port <= 65_535
        end
        CRYSTAL
      File.write(source, fixture)
      capture_result_within([crystal, "tool", "bounds-specs", source, "-o", output]).should be_success
      args = [crystal, "spec", output, "--no-color", "-e", "refuses port ="]
      capture_result_within(args).should(be_success).output.should contain("2 examples, 0 failures")
      {"got \#{port - 1}", "got 65535", "got \#{port.clamp(1, 65_535)}"}.each do |message|
        File.write(source, fixture.sub("got \#{port}", message))
        capture_result_within(args).should(be_failure(1)).output.should contain("2 examples, 2 failures")
      end
    end
  end

  it "holds a bounded nullable parameter at nil while another varies" do
    with_tempfile("nilable.cr", "nilable_spec.cr") do |source, output|
      fixture = <<-'CRYSTAL'
        @[Bounds(a: 1..2, b: 3..4)]
        def pair(a : Int32?, b : Int32)
          raise ArgumentError.new("Invalid b") unless 3 <= b <= 4
          raise ArgumentError.new("Invalid a") unless a.nil? || 1 <= a <= 2
          a.not_nil! if b == 4
        end
        CRYSTAL
      File.write(source, fixture)
      capture_result_within([crystal, "tool", "bounds-specs", source, "-o", output]).should be_success
      run = capture_result_within([crystal, "spec", output, "--no-color"])
      run.should(be_failure(1)).output.should contain("14 examples, 0 failures, 1 errors, 0 pending")
      run.output.should contain("accepts b = 4")
      File.write(source, fixture.sub("a.not_nil! if b == 4", "a"))
      capture_result_within([crystal, "spec", output, "--no-color"]).should(be_success).output.should contain("14 examples, 0 failures, 0 errors, 0 pending")
    end
  end

  it "leaves both outputs absent when the second write or link fails" do
    with_tempfile("second.cr", "first_spec.cr", "locked", "folded") do |source, output, locked, folded|
      File.write(source, "@[Bounds(x: 1..2)]\ndef second(x : Int32)\nend")
      Dir.mkdir(locked)
      File.chmod(locked, 0o555)
      begin
        # A process that ignores directory permissions (root) cannot see this failure.
        unless File::Info.writable?(locked)
          result = capture_result_within([crystal, "tool", "bounds-specs", source, "-o", output, "--openapi", File.join(locked, "second.json")])
          result.should be_failure(1)
          File.exists?(output).should be_false
          Dir.children(locked).should be_empty
        end
      ensure
        File.chmod(locked, 0o755)
      end

      Dir.mkdir(folded)
      File.write(File.join(folded, "probe"), "")
      # Only a case-insensitive volume, such as the default on macOS, folds OUT.cr into out.cr.
      if File.exists?(File.join(folded, "PROBE"))
        File.delete(File.join(folded, "probe"))
        result = capture_result_within([crystal, "tool", "bounds-specs", source, "-o", File.join(folded, "out.cr"), "--openapi", File.join(folded, "OUT.cr")])
        result.should be_failure(1)
        Dir.children(folded).should be_empty
      end
    end
  end

  it "refuses a named limit that rounds at Float32, writes nothing, and accepts the value it names" do
    with_tempfile("wide.cr", "wide_spec.cr", "wide.json") do |source, output, schema|
      File.write(source, "LIMIT = 18014399583223809_i64\n@[Bounds(x: 0.0..LIMIT)]\ndef scale(x : Float32)\nend")
      args = [crystal, "tool", "bounds-specs", source, "-o", output, "--openapi", schema]
      result = capture_result_within(args)
      result.should(be_failure(1)).error.should contain("limit LIMIT = 18014399583223809 for 'x : Float32' rounds at Float32 precision; the nearest Float32 value to write is 18014400656965632.0")
      File.exists?(output).should be_false
      File.exists?(schema).should be_false
    end
    run = run_boundary_specs(<<-'CRYSTAL', 8_u8)
      LIMIT = 18014400656965632_i64

      @[Bounds(x: 0.0..LIMIT)]
      def scale(x : Float32)
        raise ArgumentError.new("Invalid x") unless 0.0_f32 <= x <= LIMIT.to_f32
      end
      CRYSTAL
    expected_value = 18014400656965632.0
    run.should contain("accepts x = Float32.new(#{expected_value})")
  end

  it "selects bounded methods produced by a macro and by {% if %} in the source" do
    with_tempfile("expanded.cr", "expanded_helper.cr", "expanded_spec.cr") do |source, helper, output|
      File.write(helper, <<-'CRYSTAL')
        @[Bounds(level: 1..2)]
        def helper_level(level : Int32)
        end
        CRYSTAL
      File.write(source, <<-'CRYSTAL')
        require "./expanded_helper"

        macro bounded_reader(name)
          @[Bounds(value: 1..2)]
          def {{name.id}}(value : Int32)
            raise ArgumentError.new("Invalid value") unless 1 <= value <= 2
          end
        end

        bounded_reader read_one

        {% if true %}
          @[Bounds(count: 1..1)]
          def read_two(count : Int32)
            raise ArgumentError.new("Invalid count") unless count == 1
          end
        {% end %}
        CRYSTAL
      capture_result_within([crystal, "tool", "bounds-specs", source, "-o", output]).should be_success
      generated = File.read(output)
      generated.should contain(%(describe "::read_one"))
      generated.should contain(%(describe "::read_two"))
      generated.should_not contain("helper_level")
      run = capture_result_within([crystal, "spec", output, "--no-color"])
      run.should(be_success).output.should contain("13 examples, 0 failures, 0 errors, 0 pending")
    end
  end

  it "creates outputs with the process umask" do
    {"022" => 0o644, "027" => 0o640}.each do |mask, mode|
      with_tempfile("umask.cr", "umask_spec.cr", "umask.json") do |source, output, schema|
        File.write(source, "@[Bounds(x: 1..2)]\ndef masked(x : Int32)\nend")
        command = %(umask #{mask} && exec "$0" tool bounds-specs "$1" -o "$2" --openapi "$3")
        capture_result_within(["/bin/sh", "-c", command, crystal, source, output, schema]).should be_success
        File.info(output).permissions.value.should eq(mode)
        File.info(schema).permissions.value.should eq(mode)
      end
    end
  end

  it "generates specs for a same-signature override and an abstract implementation" do
    run = run_boundary_specs(<<-'CRYSTAL', 14_u8)
      class Parent
        def f(x : Int32)
        end
      end

      class Child < Parent
        @[Bounds(x: 1..2)]
        def f(x : Int32)
          raise ArgumentError.new("Invalid x") unless 1 <= x <= 2
        end
      end

      abstract class Shape
        abstract def area(x : Int32)
      end

      class Square < Shape
        @[Bounds(x: 1..2)]
        def area(x : Int32)
          raise ArgumentError.new("Invalid x") unless 1 <= x <= 2
        end
      end
      CRYSTAL
    run.should contain("refuses x = 3")
  end

  it "refuses an inexact Float32 literal and a constant whose own literal overflows, naming the value to write" do
    with_tempfile("ratio.cr", "ratio_spec.cr") do |source, output|
      {
        "@[Bounds(x: 0.0..0.1)]\ndef ratio(x : Float32)\nend"                                   => "limit 0.1 for 'x : Float32' rounds at Float32 precision; the nearest Float32 value to write is 0.100000001490116119384765625",
        "HUGE = 1.0e100_f32\n@[Bounds(x: 0.0..HUGE)]\ndef ratio(x : Float64)\nend"              => "limit HUGE for 'x : Float64' holds 1.0e100_f32, which overflows at Float32 precision; the nearest Float32 value to write is 3.4028234663852885981170418348451692544e38",
        "TINY : Float32 = 1e-50\n@[Bounds(x: 0.0..TINY)]\ndef ratio(x : Float32)\nend"          => "limit TINY for 'x : Float32' holds 1e-50, which underflows to 0.0 at Float32 precision; the nearest Float32 value to write is 0.0",
        "@[Bounds(x: 0.0..1e9223372036854775807)]\ndef ratio(x : Float64)\nend"                 => "limit 1e9223372036854775807 for 'x : Float64' overflows at Float64 precision",
        "TINY = 1.0e-9223372036854775808\n@[Bounds(x: 0.0..TINY)]\ndef ratio(x : Float64)\nend" => "limit TINY for 'x : Float64' holds 1.0e-9223372036854775808, which underflows to 0.0 at Float64 precision",
      }.each do |code, message|
        File.write(source, code)
        {[crystal, "build", "--no-codegen", "--no-color", source], [crystal, "tool", "bounds-specs", source, "-o", output]}.each do |args|
          result = capture_result_within(args)
          result.should(be_failure(1)).error.should contain(message)
          result.error.should_not contain("bug in the Crystal compiler")
          File.exists?(output).should be_false
        end
      end
    end
    run = run_boundary_specs(<<-'CRYSTAL', 8_u8)
      @[Bounds(x: 0.0..0.100000001490116119384765625)]
      def ratio(x : Float32)
        raise ArgumentError.new("Invalid x") unless 0.0_f32 <= x <= 0.1_f32
      end
      CRYSTAL
    run.should contain("accepts x = Float32.new(#{0.1_f32.to_f64})")
  end

  it "FX09: refuses a named default of the wrong length in build, docs and the tool" do
    fixture = %(TITLE = "abc"\n@[Bounds(title: 1..2)]\ndef heading(title : String = TITLE)\ntitle\nend)
    expect_default_refusal(fixture, "default TITLE for 'title' has 3 characters, outside 1..2")
  end

  it "FX10: refuses a named default missing from the list in build, docs and the tool" do
    fixture = %(MODE = "blue"\n@[Bounds(mode: ["red", "gold"])]\ndef color_for(mode : String = MODE)\nmode\nend\ncolor_for)
    expect_default_refusal(fixture, %(default MODE for 'mode' is not one of ["red", "gold"]))
  end

  it "refuses a default outside its bound in build and in the tool, and fails the generated default call for one known only at run time" do
    with_tempfile("default.cr", "default_spec.cr") do |source, output|
      fixture = <<-'CRYSTAL'
        @[Bounds(x: 1..10)]
        def scaled(x : Int32 = 0)
          raise ArgumentError.new("Invalid x") unless 1 <= x <= 10
        end
        CRYSTAL
      File.write(source, fixture)
      {[crystal, "build", "--no-codegen", "--no-color", source], [crystal, "tool", "bounds-specs", source, "-o", output]}.each do |args|
        capture_result_within(args).should(be_failure(1)).error.should contain("default 0 for 'x' is outside 1..10")
        File.exists?(output).should be_false
      end
      # A default the compiler cannot compute is checked when the generated
      # spec calls the method with it.
      File.write(source, fixture.sub("x : Int32 = 0", %(x : Int32 = "".size)))
      capture_result_within([crystal, "build", "--no-codegen", "--no-color", source]).should be_success
      capture_result_within([crystal, "tool", "bounds-specs", source, "-o", output]).should be_success
      run = capture_result_within([crystal, "spec", output, "--no-color"])
      run.should(be_failure(1)).output.should contain("7 examples, 0 failures, 1 errors, 0 pending")
      run.output.should contain("uses the default for x")
    end
  end

  it "runs the source's top-level code before the examples, and still runs them when that code exits" do
    with_tempfile("toplevel.cr", "toplevel_spec.cr") do |source, output|
      fixture = <<-'CRYSTAL'
        puts "top-level code ran"

        @[Bounds(x: 1..2)]
        def unguarded(x : Int32)
        end
        CRYSTAL
      File.write(source, fixture)
      capture_result_within([crystal, "tool", "bounds-specs", source, "-o", output]).should be_success
      run = capture_result_within([crystal, "spec", output, "--no-color"])
      run.should(be_failure(1)).output.should start_with("top-level code ran\n")
      run.output.should contain("7 examples, 2 failures, 0 errors, 0 pending")
      # The source is required after the examples, so they are listed
      # before its top-level code runs: an exit there still runs them.
      File.write(source, fixture + "\nexit 0\n")
      run = capture_result_within([crystal, "spec", output, "--no-color"])
      run.should(be_failure(1)).output.should start_with("top-level code ran\n")
      run.output.should contain("7 examples, 2 failures, 0 errors, 0 pending")
    end
  end

  it "refuses a 0..65_536 length bound by name and writes nothing" do
    with_tempfile("long.cr", "long_spec.cr", "long.json") do |source, output, schema|
      File.write(source, "@[Bounds(s: 0..65_536)]\ndef long(s : String)\nend")
      result = capture_result_within([crystal, "tool", "bounds-specs", source, "-o", output, "--openapi", schema])
      result.should(be_failure(1)).error.should contain("generated length 65537 exceeds 65536 for 's'")
      File.exists?(output).should be_false
      File.exists?(schema).should be_false
      File.write(source, "@[Bounds(s: 0..65_535)]\ndef long(s : String)\nend")
      capture_result_within([crystal, "tool", "bounds-specs", source, "-o", output, "--openapi", schema]).should be_success
      File.exists?(output).should be_true
      File.read(schema).should contain(%("maxLength": 65535))
    end
  end

  it "refuses Bounds inside a method body in every form, in build and in the tool" do
    with_tempfile("body.cr", "body_spec.cr") do |source, output|
      valid = "@[Bounds(x: 1..2)]\ndef ok(x : Int32)\nend\n"
      {
        "def read\n@[Bounds(x: 1..2)]\ny = 1\nend\ndef read\n2\nend\np read",
        "def read\n{% begin %}\n@[Bounds(x: 1..2)]\ny = 1\n{% end %}\nend",
        "def read : Int32\n{% if true %}\n@[Bounds(x: 1..2)]\n1\n{% end %}\nend\np read",
        "def read\n{% begin %}\n@[:: Bounds(x: 1..2)]\ny = 1\n{% end %}\nend",
      }.each do |code|
        File.write(source, valid + code)
        {[crystal, "build", "--no-codegen", "--no-color", source], [crystal, "tool", "bounds-specs", source, "-o", output]}.each do |args|
          capture_result_within(args).should(be_failure(1)).error.should contain("@[Bounds] applies to methods. Name the parameters on the method annotation")
          File.exists?(output).should be_false
        end
      end
    end
  end

  it "PL35: accepts discarded macro inputs and refuses pasted code at expansion" do
    argument = "begin\n@[Bounds(x: 3..4)]\ny = 9\nend"
    {"42", "{{ x }}"}.each do |expansion|
      with_tempfile("inputs.cr", "inputs_spec.cr", "inputs_docs") do |source, output, docs|
        File.write(source, <<-CRYSTAL)
          @[Bounds(valid: :non_nil)]
          def sentinel(valid : Bool) : Bool
            valid
          end
          macro pick(x = #{argument})
            #{expansion}
          end
          def preview
            pick
            pick(#{argument})
          end
          def unused
            pick(#{argument})
          end
          preview
          CRYSTAL
        capture_result_within([crystal, "docs", "--project-name=Inputs", "--project-version=1", "-o", docs, source]).should be_success
        {[crystal, "build", "--no-codegen", "--no-color", source], [crystal, "tool", "bounds-specs", source, "-o", output]}.each do |args|
          result = capture_result_within(args)
          if expansion == "42"
            result.should be_success
          else
            result.should(be_failure(1)).error.should contain("@[Bounds] applies to methods")
          end
        end
        File.exists?(output).should eq(expansion == "42")
      end
    end
  end

  it "refuses what a macro writes into a called body, in build and in the tool, which types the same program" do
    with_tempfile("written.cr", "written_spec.cr") do |source, output|
      valid = "@[Bounds(x: 1..2)]\ndef ok(x : Int32)\nend\n"
      {
        "macro limits\n@[Bounds(x: 1..2)]\ny = 1\nend\ndef read\nlimits\nend\np read",
        "macro limits\n@[Bounds(x: 1..2)]\ny = 1\nend\ndef read\nlimits\n1\nend",
        %(def read\n{{ "@[Bounds(x: 1..2)]\\ny = 1".id }}\nend\np read),
        "alias MyBounds = Bounds\ndef read\n@[MyBounds(x: 1..2)]\ny = 1\ny\nend",
      }.each do |code|
        File.write(source, valid + code)
        {[crystal, "build", "--no-codegen", "--no-color", source], [crystal, "tool", "bounds-specs", source, "-o", output]}.each do |args|
          capture_result_within(args).should(be_failure(1)).error.should contain("@[Bounds] applies to methods. Name the parameters on the method annotation")
          File.exists?(output).should be_false
        end
      end
    end
  end

  it "reads Bounds text in a string, a comment or a namespace's own annotation as what it is, in build and in the tool" do
    with_tempfile("text.cr", "text_spec.cr") do |source, output|
      valid = "@[Bounds(x: 1..2)]\ndef ok(x : Int32)\nend\n"
      {
        %(def read\n{% begin %}\n"@[Bounds(x: 1..2)]"\n{% end %}\nend\np read),
        "def read\n{% begin %}\n# @[\t::Bounds(x: 1..2)]\ny = 1\n{% end %}\n1\nend\np read",
        "module Mine\nannotation Bounds\nend\ndef self.read\n@[Bounds]\nx = 1\nx\nend\nend\np Mine.read",
      }.each do |code|
        File.write(source, valid + code)
        capture_result_within([crystal, "build", "--no-codegen", "--no-color", source]).should be_success
        capture_result_within([crystal, "tool", "bounds-specs", source, "-o", output]).should be_success
        File.delete(output)
      end
    end
  end

  it "refuses an unknown annotation on a local variable, in build and in the tool" do
    with_tempfile("unknown.cr", "unknown_spec.cr") do |source, output|
      File.write(source, "@[Bounds(x: 1..2)]\ndef ok(x : Int32)\nend\n@[NoSuchAnnotation]\ny = 1\np y")
      {[crystal, "build", "--no-codegen", "--no-color", source], [crystal, "tool", "bounds-specs", source, "-o", output]}.each do |args|
        capture_result_within(args).should(be_failure(1)).error.should contain("undefined constant NoSuchAnnotation")
        File.exists?(output).should be_false
      end
    end
  end

  it "refuses to write a spec whose calls would not compile, and writes nothing" do
    with_tempfile("broken.cr", "broken_spec.cr", "broken.json") do |source, output, schema|
      File.write(source, "@[Bounds(x: 1..2)]\ndef broken(x : Int32) : Int32\n  x.no_such_method\nend\n")
      capture_result_within([crystal, "build", "--no-codegen", "--no-color", source]).should be_success
      result = capture_result_within([crystal, "tool", "bounds-specs", source, "-o", output, "--openapi", schema])
      result.should(be_failure(1)).error.should contain("cannot write a spec that passes: the generated call broken(x: 1) does not compile: undefined method 'no_such_method' for Int32")
      File.exists?(output).should be_false
      File.exists?(schema).should be_false
    end
  end

  it "refuses Bounds inside a constant's value, in build and in the tool" do
    with_tempfile("constant.cr", "constant_spec.cr") do |source, output|
      valid = "@[Bounds(x: 1..2)]\ndef ok(x : Int32)\nend\n"
      {
        "LIMIT = begin\n@[Bounds(x: 1..2)]\ny = 1\ny\nend\np LIMIT",
        "class Holder\nSIZE = begin\n@[Bounds(x: 1..2)]\n1\nend\nend\np Holder::SIZE",
        "F = ->(x : Int32) do\n@[Bounds(x: 1..2)]\ny = x\ny\nend\np F.call(1)",
        # In the text of a macro block there, read or not (#490).
        "LIMIT = begin\n{% begin %}\n@[Bounds(x: 1..2)]\ny = 1\ny\n{% end %}\nend",
        "LIMIT = begin\n{% if true %}\n@[Bounds(x: 1..2)]\ny = 1\ny\n{% end %}\nend\np LIMIT",
      }.each do |code|
        File.write(source, valid + code)
        {[crystal, "build", "--no-codegen", "--no-color", source], [crystal, "tool", "bounds-specs", source, "-o", output]}.each do |args|
          capture_result_within(args).should(be_failure(1)).error.should contain("@[Bounds] applies to methods. Name the parameters on the method annotation")
          File.exists?(output).should be_false
        end
      end
    end
  end

  it "probes a wrong type for a union of Bool, String and Char and holds unbounded Object and Value parameters at nil" do
    run = run_boundary_specs(<<-'CRYSTAL', 10_u8)
      @[Bounds(x: :nilable)]
      def select_value(x : Bool | String | Char | Nil)
        x
      end

      @[Bounds(x: 1..2)]
      def pick(x : Int32, y : Object, z : Value)
        raise ArgumentError.new("Invalid x") unless 1 <= x <= 2
        raise "fixture" unless y.nil? && z.nil?
      end
      CRYSTAL
    run.should contain("refuses the wrong type for x")
    run.should contain("accepts x = 2")
  end

  it "refuses a method whose return or parameter type names a private type, and writes nothing" do
    with_tempfile("hidden.cr", "hidden_spec.cr", "hidden.json") do |source, output, schema|
      {
        "private class Secret\nend\n@[Bounds(returns: :non_nil)]\ndef secrets : Array(Secret)\n[] of Secret\nend"                           => "return type Array(Secret) of ::secrets names Secret, which is private to its file",
        "private class Secret\nend\n@[Bounds(x: 1..2)]\ndef pick(x : Int32, list : {Secret} = {Secret.new})\nend"                           => "type Tuple(Secret) of 'list' in ::pick names Secret, which is private to its file",
        "class Maker\ndef initialize(*args : Int32)\nend\n@[Bounds(x: 1..2)]\ndef check(x : Int32)\nend\nend"                               => "cannot construct a receiver for Maker#check: Maker.new needs arguments",
        "class Shown\nend\nprivate class Secret < Shown\nend\n@[Bounds(x: 1..2)]\ndef pick(x : Int32, y : Shown | Secret = Shown.new)\nend" => "type Shown | Secret of 'y' in ::pick names Secret, which is private to its file",
      }.each do |code, message|
        File.write(source, code)
        result = capture_result_within([crystal, "tool", "bounds-specs", source, "-o", output, "--openapi", schema])
        result.should(be_failure(1)).error.should contain(message)
        File.exists?(output).should be_false
        File.exists?(schema).should be_false
      end
    end
  end

  it "writes an output whose name is the longest the directory accepts and leaves the folder as it was for one byte more" do
    with_tempfile("long_name.cr", "long_names") do |source, folder|
      File.write(source, "@[Bounds(x: 1..2)]\ndef long_name(x : Int32)\nend")
      Dir.mkdir(folder)
      File.write(File.join(folder, "keep.txt"), "keep")
      longest = "#{"n" * 247}_spec.cr"
      longest.bytesize.should eq(255)
      capture_result_within([crystal, "tool", "bounds-specs", source, "-o", File.join(folder, longest)]).should be_success
      Dir.children(folder).sort.should eq(["keep.txt", longest])
      File.read(File.join(folder, longest)).should contain(%(describe "::long_name"))
      File.delete(File.join(folder, longest))

      # 256 bytes is past the name limit: the run fails after staging the
      # first output, and the folder keeps only what it had.
      result = capture_result_within([crystal, "tool", "bounds-specs", source, "-o", File.join(folder, "first_spec.cr"), "--openapi", File.join(folder, "n#{longest}")])
      result.should be_failure(1)
      Dir.children(folder).should eq(["keep.txt"])
      File.read(File.join(folder, "keep.txt")).should eq("keep")
    end
  end
end

# Writes *fixture*, generates its spec and runs it, returning the run.
private def run_case_specs(fixture : String) : Process::Result
  with_tempfile("case.cr", "case_spec.cr") do |source, output|
    File.write(source, fixture)
    capture_result_within([crystal, "tool", "bounds-specs", source, "-o", output]).should be_success
    capture_result_within([crystal, "spec", output, "--no-color", "--verbose"], limit: 180.seconds)
  end
end

# The #442 case book (CASES.md in the PR's evidence folder): one example per
# case that needs the generated spec run or the output folder inspected,
# named with the case id. Every case is an ordinary example.
describe "crystal tool bounds-specs case book" do
  it "WT01: runs a wrong-type probe for a :nilable union of Bool, String, Char and Nil" do
    run = run_boundary_specs("@[Bounds(x: :nilable)]\ndef select_value(x : Bool | String | Char | Nil)\n  x\nend\n", 3_u8)
    run.should contain("refuses the wrong type for x")
  end

  it "WT05: runs a wrong-type probe for a union with an enum a symbol literal would autocast to" do
    run = run_boundary_specs("enum Color\n  Wrong\nend\n\n@[Bounds(x: :nilable)]\ndef take(x : Bool | String | Char | Color | Nil)\n  x\nend\n", 3_u8)
    run.should contain("refuses the wrong type for x")
  end

  it "FX01: runs the calls that hold required unbounded Object and Value parameters at nil" do
    run = run_boundary_specs(<<-'CRYSTAL', 7_u8)
      @[Bounds(x: 1..2)]
      def pick(x : Int32, y : Object, z : Value)
        raise ArgumentError.new("Invalid x") unless 1 <= x <= 2
        raise "fixture" unless y.nil? && z.nil?
        x
      end
      CRYSTAL
    run.should contain("accepts x = 2")
  end

  it "VIS09: runs the specs of a method whose receiver takes only **opts" do
    run = run_boundary_specs(<<-'CRYSTAL', 7_u8)
      class Maker
        def initialize(**opts)
        end

        @[Bounds(x: 1..2)]
        def check(x : Int32)
          raise ArgumentError.new("Invalid x") unless 1 <= x <= 2
          x
        end
      end
      CRYSTAL
    run.should contain("accepts x = 2")
  end

  it "OUT01: writes an output whose name is 255 bytes" do
    with_tempfile("out01.cr", "out01") do |source, folder|
      File.write(source, "@[Bounds(x: 1..2)]\ndef out01(x : Int32)\nend")
      Dir.mkdir(folder)
      name = "#{"a" * 247}_spec.cr"
      capture_result_within([crystal, "tool", "bounds-specs", source, "-o", File.join(folder, name)]).should be_success
      Dir.children(folder).should eq([name])
    end
  end

  it "OUT02: refuses an output whose name is 256 bytes and leaves the folder as it was" do
    with_tempfile("out02.cr", "out02") do |source, folder|
      File.write(source, "@[Bounds(x: 1..2)]\ndef out02(x : Int32)\nend")
      Dir.mkdir(folder)
      capture_result_within([crystal, "tool", "bounds-specs", source, "-o", File.join(folder, "#{"a" * 248}_spec.cr")]).should be_failure(1)
      Dir.children(folder).should be_empty
    end
  end

  it "WT02 (#498): runs a wrong-type probe the compiler refuses for a union that also accepts Symbol and Int32" do
    run = run_boundary_specs("@[Bounds(x: :nilable)]\ndef select_value(x : Bool | String | Char | Symbol | Int32 | Nil)\n  x\nend\n", 3_u8)
    run.should contain("refuses the wrong type for x")
  end

  it "WT03 (#498): runs a wrong-type probe for a union of Bool, String, Char, Symbol and Nil" do
    run = run_boundary_specs("@[Bounds(x: :nilable)]\ndef select_value(x : Bool | String | Char | Symbol | Nil)\n  x\nend\n", 3_u8)
    run.should contain("refuses the wrong type for x")
  end

  it "OTH01 (#467): a bounded initialize gets specs through Type.new, the OpenAPI key Type.new and docs under .new" do
    with_tempfile("crate.cr", "crate_spec.cr", "crate.json", "crate_docs") do |source, output, schema, docs|
      File.write(source, <<-'CRYSTAL')
        class Crate
          @[Bounds(size: 1..2)]
          def initialize(size : Int32)
            raise ArgumentError.new("Invalid size") unless 1 <= size <= 2
          end
        end
        CRYSTAL
      capture_result_within([crystal, "tool", "bounds-specs", source, "-o", output, "--openapi", schema]).should be_success
      File.read(output).should contain("Crate.new(size: 2)")
      File.read(schema).should contain(%("Crate.new"))
      run = capture_result_within([crystal, "spec", output, "--no-color", "--verbose"])
      run.should(be_success).output.should contain("7 examples, 0 failures, 0 errors, 0 pending")
      run.output.should contain("Crate.new")
      run.output.should contain("accepts size = 2")
      run.output.should contain("refuses missing size")

      capture_result_within([crystal, "docs", "--project-name=Crate", "--project-version=1", "-o", docs, source]).should be_success
      page = File.read(File.join(docs, "Crate.html"))
      start = page.index(%(id="new(size:Int32)-class-method")) || fail "expected the constructor on the page"
      section = page[start..]
      section.should contain("<strong>Bounds</strong>")
      section.should contain("<code>size</code> 1..2 (non-nil)")
    end
  end

  it "OTH02 (#468): runs the specs of a keyword-only method" do
    run = run_boundary_specs(<<-'CRYSTAL', 7_u8)
      @[Bounds(port: 1..2)]
      def connect(*, port : Int32)
        raise ArgumentError.new("Invalid port") unless 1 <= port <= 2
        port
      end
      CRYSTAL
    run.should contain("accepts port = 2")
  end

  it "CT17 (#472): runs the specs of a class method on a generic class" do
    run = run_boundary_specs(<<-'CRYSTAL', 7_u8)
      class Box(T)
        @[Bounds(x: 1..2)]
        def self.read(x : Int32)
          raise ArgumentError.new("Invalid x") unless 1 <= x <= 2
          x
        end
      end
      CRYSTAL
    run.should contain("Box(T).read")
    run.should contain("accepts x = 2")
  end

  it "OTH06 (#471): runs the specs of a byte-count bound on Bytes, and catches a guard one byte too wide" do
    fixture = <<-'CRYSTAL'
      @[Bounds(b: 1..16)]
      def take(b : Bytes)
        raise ArgumentError.new("Invalid b") unless 1 <= b.size <= 16
        b.size
      end
      CRYSTAL
    run = run_boundary_specs(fixture, 7_u8)
    run.should contain("accepts b = Bytes.new(16)")
    run.should contain("refuses b = Bytes.new(17)")
    run_case_specs(fixture.sub("b.size <= 16", "b.size <= 17")).should be_failure(1)
  end

  it "FX08: writes nothing for a length bound on Array(Int), which builds but which no call can pass" do
    with_tempfile("abstract.cr", "abstract_spec.cr") do |source, output|
      File.write(source, "@[Bounds(x: 0..2)]\ndef take(x : Array(Int)) : Int32\n  x.size\nend\n")
      capture_result_within([crystal, "build", "--no-codegen", "--no-color", source]).should be_success
      result = capture_result_within([crystal, "tool", "bounds-specs", source, "-o", output])
      result.should(be_failure(1)).error.should contain("cannot write a spec that passes: the generated call take(x: Array(Int).new(0, 0)) does not compile: can't use Int as generic type argument yet, use a more specific type")
      File.exists?(output).should be_false
    end
  end

  it "FX06 (#471): -o and --openapi both write for a length bound on Array(Item?), and the spec passes" do
    with_tempfile("items.cr", "items_spec.cr", "items.json") do |source, output, schema|
      File.write(source, <<-'CRYSTAL')
        class Item
        end

        @[Bounds(x: 0..2)]
        def take(x : Array(Item?)) : Int32
          raise ArgumentError.new("Invalid x") unless x.size <= 2
          x.size
        end
        CRYSTAL
      capture_result_within([crystal, "tool", "bounds-specs", source, "-o", output, "--openapi", schema]).should be_success
      File.read(schema).should contain(%("maxItems": 2))
      File.read(schema).should_not contain(%("items"))
      run = capture_result_within([crystal, "spec", output, "--no-color"])
      run.should(be_success).output.should contain("6 examples, 0 failures, 0 errors, 0 pending")
    end
  end

  it "OTH03 (#469): a source that exits at the top level still has its examples run and reported" do
    run = run_case_specs("@[Bounds(v: 1..2)]\ndef ok(v : Int32)\n  raise ArgumentError.new(\"Invalid v\") unless 1 <= v <= 2\n  v\nend\nexit\n")
    run.should(be_success).output.should contain("7 examples, 0 failures, 0 errors, 0 pending")
    run = run_case_specs("@[Bounds(v: 1..2)]\ndef ok(v : Int32)\n  raise ArgumentError.new(\"Invalid v\") unless 1 <= v <= 2\n  v\nend\nexit 3\n")
    run.status.success?.should be_false
  end

  # The documented limit of OTH03: `LibC._exit` ends the process without
  # running anything registered to run at exit, the examples included, and
  # no code of the spec can run after it.
  it "OTH03 limit: a source that calls LibC._exit at the top level ends the run before any example is reported" do
    run = run_case_specs("@[Bounds(v: 1..2)]\ndef ok(v : Int32)\n  v\nend\nLibC._exit(0)\n")
    run.output.should_not contain("examples,")
  end

  it "OTH04 (#470): the generated spec fails a float guard that lets NaN through" do
    run = run_case_specs("@[Bounds(x: 0.0..1.0)]\ndef ratio(x : Float64)\n  raise ArgumentError.new(\"Invalid x\") if x < 0.0 || x > 1.0\n  x\nend\n")
    run.should(be_failure(1)).output.should contain("refuses x = Float64::NAN")
    run_boundary_specs("@[Bounds(x: 0.0..1.0)]\ndef ratio(x : Float64)\n  raise ArgumentError.new(\"Invalid x\") unless 0.0 <= x <= 1.0\n  x\nend\n", 8_u8).should contain("refuses x = Float64::NAN")
  end

  it "OTH05 (#470): the generated spec fails a one-sided guard on an allowed-value list" do
    run = run_case_specs("@[Bounds(mode: [1, 2])]\ndef pick(mode : Int32)\n  raise ArgumentError.new(\"Invalid mode\") unless mode >= 1\n  mode\nend\n")
    run.should(be_failure(1)).output.should contain("refuses mode = 3")
    run_boundary_specs("@[Bounds(mode: [1, 2])]\ndef pick(mode : Int32)\n  raise ArgumentError.new(\"Invalid mode\") unless mode == 1 || mode == 2\n  mode\nend\n", 7_u8).should contain("refuses mode = 0")
  end

  {% if flag?(:darwin) %}
    # A FAT volume has no hard links. The tool tries the folder before it
    # compiles anything, so nothing is written there or beside it.
    it "OUT03 (#483): refuses an output folder on a filesystem without hard links up front, naming the folder and the missing hard links" do
      with_tempfile("out03.cr", "out03.dmg", "out03.json") do |source, image, schema|
        File.write(source, "@[Bounds(x: 1..2)]\ndef out03(x : Int32)\nend")
        Process.run("hdiutil", ["create", "-size", "16m", "-fs", "MS-DOS", "-volname", "B442FAT", image]).success?.should be_true
        attach = Process.capture_result("hdiutil", "attach", "-nobrowse", image)
        volume = attach.output.lines.compact_map { |line| line.split('\t').last.strip.presence }.find!(&.starts_with?("/Volumes/"))
        begin
          message = "#{volume} does not support hard links, which keep an output from replacing a file; write the outputs to a folder on a filesystem that has them"
          result = capture_result_within([crystal, "tool", "bounds-specs", source, "-o", File.join(volume, "out03_spec.cr")])
          result.should(be_failure(1)).error.should contain(message)
          # One output on the volume refuses the other too, before either is written.
          result = capture_result_within([crystal, "tool", "bounds-specs", source, "-o", File.join(volume, "out03_spec.cr"), "--openapi", schema])
          result.should(be_failure(1)).error.should contain(message)
          File.exists?(schema).should be_false
          Dir.children(volume).reject(&.starts_with?('.')).should be_empty
        ensure
          Process.run("hdiutil", ["detach", volume])
        end
      end
    end
  {% end %}
end
