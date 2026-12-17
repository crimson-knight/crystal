require "./spec_helper"
require "json"

private struct WorklistRow
  include JSON::Serializable

  getter subject : String
  getter file : String
  getter line : UInt32
  getter scope : String
  getter instance_count : UInt64?
  getter llvm_functions_avoided : UInt32?
  getter code_bytes_avoided : UInt64?
  getter typed_copies : UInt32
  getter receiver_count : UInt32
  getter participating_copies : UInt32
  getter copies_avoided : UInt32
  @[JSON::Field(key: "signatures")]
  getter list_of_signatures : Array(String)
  @[JSON::Field(key: "suggested")]
  getter list_of_suggestions : Array(String)
  getter instance_bytes : UInt64?
  getter narrowed_bytes : UInt64?
  getter allocated_bytes : UInt64?
  getter narrowed_allocated_bytes : UInt64?
end

private def worklist(source : String, flags : Array(String) = [] of String) : Array(WorklistRow)
  with_tempfile("worklist.cr") do |path|
    File.write(path, source)
    result = capture_result_within([crystal, "tool", "type-worklist", path, "--format", "json", "--scope", "app", "--prelude", "empty"] + flags)
    result.should be_success
    Array(WorklistRow).from_json(result.output)
  end
end

private METHODS_FOR_WORKLIST = <<-CRYSTAL
  def single(value)
    value
  end

  def varied(value)
    value
  end

  single(3)
  varied(1)
  varied(2_i64)
  varied(3)
  CRYSTAL

describe "crystal tool type-worklist" do
  # The reference programs are external to this repository. Preserve their
  # acceptance data as readable fixtures for consumers of the JSON schema.
  it "reads the three ranked fixtures and accounts for every Hash specialization" do
    fixtures = {
      "reference_app" => 97_u32,
      "tier_50"       => 221_u32,
      "compiler"      => 236_u32,
    }
    fixtures.each do |fixture, receivers|
      path = File.expand_path("../../ASTRA-OUT/#{fixture}.json", __DIR__)
      rows = Array(WorklistRow).from_json(File.read(path))
      rows.size.should eq(100)
      first = rows.first
      first.subject.should eq("Hash#fit_in_indices")
      first.file.should eq("src/hash.cr")
      first.line.should eq(869)
      first.receiver_count.should eq(receivers)
      first.typed_copies.should eq(receivers * 2_u32)
      first.participating_copies.should eq(first.typed_copies)
      first.copies_avoided.should eq(receivers)
      first.list_of_suggestions.should eq(["(Int64)"])
      rows.each do |row|
        row.list_of_signatures.size.should eq(row.typed_copies)
        row.list_of_suggestions.should_not be_empty
        row.copies_avoided.should be <= row.participating_copies
        row.participating_copies.should be <= row.typed_copies
      end
      rows.each_cons_pair do |earlier, later|
        earlier.copies_avoided.should be >= later.copies_avoided
      end
    end
  end

  describe "#run" do
    it "analyzes only the active release and user-defined branches" do
      source = <<-CRYSTAL
        def mode(value)
          value
        end
        {% if flag?(:release) %}
          mode(1_i64)
        {% else %}
          mode(1)
        {% end %}
        {% if flag?(:worklist_probe) %}
          mode(1_u8)
        {% end %}
        CRYSTAL
      worklist(source).first.list_of_suggestions.should eq(["(Int32)"])
      worklist(source, ["--release"]).first.list_of_suggestions.should eq(["(Int64)"])
      ["-D", "--define"].each do |flag|
        row = worklist(source, [flag, "worklist_probe"]).first
        row.list_of_signatures.join.should contain("(UInt8)")
        row.typed_copies.should eq(2)
        worklist(source, [flag, "different"]).first.typed_copies.should eq(1)
      end
    end

    it "shows both help forms without a file" do
      ["-h", "--help"].each do |flag|
        help = capture_result_within([crystal, "tool", "type-worklist", flag])
        help.should be_success
        help.output.should contain("Usage: crystal tool type-worklist FILE")
        help.output.should contain("--top N")
        help.output.should contain("--scope SCOPE")
      end
    end

    it "classifies an app under a lib directory relative to the project root" do
      with_tempdir do
        Dir.mkdir_p("lib/project")
        Dir.cd("lib/project") do
          File.write("main.cr", METHODS_FOR_WORKLIST)
          result = capture_result_within([crystal, "tool", "type-worklist", "main.cr", "--format", "json", "--scope", "app", "--prelude", "empty"])
          result.should be_success
          Array(WorklistRow).from_json(result.output).map(&.subject).should eq(["::varied", "::single"])
        end
      end
    end

    it "ranks typed copies, counts cache hits once and keeps single-type opportunities" do
      rows = worklist(METHODS_FOR_WORKLIST)
      rows.map(&.subject).should eq(["::varied", "::single"])
      first, second = rows
      first.file.should end_with("worklist.cr")
      first.line.should eq(5)
      first.typed_copies.should eq(2)
      first.participating_copies.should eq(2)
      first.copies_avoided.should eq(1)
      first.receiver_count.should eq(1)
      first.list_of_signatures.size.should eq(2)
      first.list_of_signatures.join.should contain("Int32")
      first.list_of_signatures.join.should contain("Int64")
      first.list_of_suggestions.should eq(["(Int64)"])
      second.typed_copies.should eq(1)
      second.copies_avoided.should eq(0)
      second.list_of_suggestions.should eq(["(Int32)"])
    end

    context "at the boundary of the requested result count" do
      it "limits the sorted result at zero, one, above the row count and UInt32::MAX" do
        worklist(METHODS_FOR_WORKLIST, ["--top", "0"]).should be_empty
        worklist(METHODS_FOR_WORKLIST, ["--top", "1"]).map(&.subject).should eq(["::varied"])
        worklist(METHODS_FOR_WORKLIST, ["--top", "3"]).size.should eq(2)
        worklist(METHODS_FOR_WORKLIST, ["--top", "4294967295"]).size.should eq(2)
      end
    end

    context "just past the boundary of accepted command arguments" do
      it "rejects negative, fractional, missing and overflowing limits and invalid scope and format" do
        with_tempfile("invalid.cr") do |path|
          File.write(path, METHODS_FOR_WORKLIST)
          ["", "-1", "1.5", "4294967296"].each do |value|
            result = capture_result_within([crystal, "tool", "type-worklist", path, "--top", value])
            result.should be_failure
            result.error.should contain("Invalid --top")
          end
          ["-D", "--define"].each do |flag|
            empty_flag = capture_result_within([crystal, "tool", "type-worklist", path, flag, ""])
            empty_flag.should be_failure
            empty_flag.error.should contain("Expected a nonempty compiler flag")
          end
          ["--scope", "--format", "--top", "--define", "-D"].each do |flag|
            result = capture_result_within([crystal, "tool", "type-worklist", path, flag])
            result.should be_failure
            result.error.should contain(flag)
          end
          ["--scope", "--format"].each do |flag|
            result = capture_result_within([crystal, "tool", "type-worklist", path, flag, "unknown"])
            result.should be_failure
            result.error.should contain("Invalid #{flag}")
          end
          missing = capture_result_within([crystal, "tool", "type-worklist"])
          missing.should be_failure
          missing.output.should be_empty
          missing.error.should contain("FILE")
          extra = capture_result_within([crystal, "tool", "type-worklist", path, path])
          extra.should be_failure
          extra.error.should contain("Expected exactly one FILE")
          absent = capture_result_within([crystal, "tool", "type-worklist", "#{path}.absent"])
          absent.should be_failure
          absent.error.should contain("invalid.cr.absent")
        end
      end
    end
  end

  it "holds receiver, overload and named argument keys fixed" do
    rows = worklist(<<-CRYSTAL)
      class Box(T)
        def accept(value)
          value
        end
      end

      Box(Int32).new.accept(1)
      Box(Int32).new.accept(1_i64)
      Box(Int64).new.accept(1_i64)
      def keyed(*, left = 1, right = 2)
        left
      end

      keyed(left: 1)
      keyed(right: 2_i64)
      CRYSTAL
    box = rows.find { |row| row.subject == "Box#accept" } || fail "Missing generic method"
    box.receiver_count.should eq(2)
    box.typed_copies.should eq(3)
    box.participating_copies.should eq(2)
    box.copies_avoided.should eq(1)
    named = rows.find { |row| row.subject == "::keyed" } || fail "Missing named calls"
    named.copies_avoided.should eq(0)
    named.list_of_signatures.join.should contain("left:")
    named.list_of_signatures.join.should contain("right:")
  end

  it "drops Nil only with assignment evidence and recalculates padding and GC granules" do
    rows = worklist(<<-CRYSTAL)
      class Sample
        @tag : Int32?
        @count : Int32
        @other : Int32?
        @unknown : Int32?
        def initialize
          @tag = 12
          @count = 255
          @other = nil
        end

        def reset
          @count = 0
        end
      end
      Sample.new.reset
      CRYSTAL
    tag = rows.find { |row| row.subject == "Sample#@tag" } || fail "Missing non-nil write"
    tag.list_of_suggestions.should eq(["Int32"])
    tag.line.should eq(2)
    count = rows.find { |row| row.subject == "Sample#@count" } || fail "Missing bounded count"
    count.list_of_suggestions.should eq(["UInt8"])
    rows.map(&.subject).should_not contain("Sample#@other")
    rows.map(&.subject).should_not contain("Sample#@unknown")

    rows = worklist(<<-CRYSTAL)
      class Layout
        @count : Int32 = 1
        @a : Int32 = 2
        @b : Int32 = 3
        @flag : Bool = true
      end
      Layout.new
      CRYSTAL
    layout = rows.find { |row| row.subject == "Layout#@b" } || fail "Missing class initializer"
    layout.instance_bytes.should eq(20)
    layout.narrowed_bytes.should eq(16)
    layout.allocated_bytes.should eq(32)
    layout.narrowed_allocated_bytes.should eq(16)
  end

  it "tracks the widest write across a reset and refuses negatives or unconstrained writes" do
    ["0", "255", "256", "65535", "65536", "-1", "value"].each_with_index do |write, index|
      rows = worklist(<<-CRYSTAL)
        class Counter
          @count : Int32 = 0
          def update(value)
            @count = #{write}
            @count = 0
          end
        end
        Counter.new.update(5)
        CRYSTAL
      field = rows.find { |row| row.subject == "Counter#@count" }
      if expected = ["UInt8", "UInt8", "UInt16", "UInt16", "UInt32"][index]?
        field.try(&.list_of_suggestions).should eq([expected])
      else
        field.should be_nil
      end
    end
  end
  it "covers mixed signs and floating widths and preserves unrepresentable integer pairs" do
    rows = worklist(<<-CRYSTAL)
      def signed(value)
        value
      end
      def huge(value)
        value
      end
      def fraction(value)
        value
      end
      def nullable(value : Int32?)
        value
      end
      signed(1_u32)
      signed(-1)
      huge(1_u128)
      huge(-1_i128)
      fraction(1_f32)
      fraction(1_f64)
      nullable(1)
      CRYSTAL
    rows.find { |row| row.subject == "::signed" }.try(&.list_of_suggestions).should eq(["(Int64)"])
    rows.find { |row| row.subject == "::huge" }.try(&.copies_avoided).should eq(0)
    rows.find { |row| row.subject == "::fraction" }.try(&.list_of_suggestions).should eq(["(Float64)"])
    rows.find { |row| row.subject == "::nullable" }.try(&.list_of_suggestions).should eq(["(Int32)"])
  end

  it "selects shard, application and standard definitions before ranking and prints text" do
    with_tempdir do
      Dir.mkdir_p("lib/example/src")
      File.write("lib/example/src/example.cr", "def dependency(value)\n value\nend\ndependency(3)")
      File.write("main.cr", "require \"./lib/example/src/example\"\n" + METHODS_FOR_WORKLIST)
      command = [crystal, "tool", "type-worklist", "main.cr", "--prelude", "empty"]
      text = capture_result_within(command + ["--scope", "app", "--top", "1", "--format", "text"])
      text.should be_success
      text.output.should contain("::varied main.cr:")
      text.output.should contain("1 avoidable")
      text.output.should contain("(Int64)")
      shards = capture_result_within(command + ["--scope", "shards", "--format", "json"])
      shards.should be_success
      Array(WorklistRow).from_json(shards.output).map(&.subject).should eq(["::dependency"])
      std = capture_result_within([crystal, "tool", "type-worklist", "main.cr", "--scope", "std", "--format", "json", "--top", "1"])
      std.should be_success
      Array(WorklistRow).from_json(std.output).map(&.scope).should eq(["std"])
    end
  end

  it "accepts a checked unsigned bound and rejects a signed value without that proof" do
    rows = worklist(<<-CRYSTAL, ["--prelude", "prelude"])
      class Bounded
        @count : Int32 = 0
        @loose : Int32 = 0
        def update(value : Int32)
          @count = value.to_u8.to_i32
          @loose = value
        end
      end
      Bounded.new.update(255)
      CRYSTAL
    rows.find { |row| row.subject == "Bounded#@count" }.try(&.list_of_suggestions).should eq(["UInt8"])
    rows.map(&.subject).should_not contain("Bounded#@loose")
  end

  it "keeps nilability across exits, conditional writes, overloads and subclasses" do
    rows = worklist(<<-CRYSTAL)
      class Early
        @tag : Int32?
        def initialize(skip : Bool)
          return if skip
          @tag = 1
        end
      end
      class Conditional
        @tag : Int32?
        def initialize(flag : Bool)
          @tag = 1 if flag
        end
      end
      class Overloaded
        @tag : Int32?
        def initialize
          @tag = 1
        end
        def initialize(skip : Bool)
        end
      end
      class Parent
        @tag : Int32?
        def initialize
          @tag = 1
        end
      end
      class Child < Parent
        def initialize
        end
      end
      class Reset
        @tag : Int32? = 1
        def clear
          @tag = nil
        end
      end
      Early.new(true)
      Conditional.new(false)
      Overloaded.new
      Overloaded.new(true)
      Parent.new
      Child.new
      Reset.new.clear
      CRYSTAL
    rows.select(&.subject.ends_with?("#@tag")).should be_empty
    rows.map(&.subject).should contain("Early#initialize")
  end

  it "selects the smallest unsigned width at each large literal boundary" do
    rows = worklist(<<-CRYSTAL, ["--prelude", "prelude"])
      class Width
        @small : Int64 = 4294967295_i64
        @larger : Int64 = 4294967296_i64
        @large : Int128 = 18446744073709551615_i128
        @largest : Int128 = 18446744073709551616_i128
        @unsigned : UInt32 = 0_u32
        def update(value : UInt8)
          @unsigned = value.to_u16.to_u32
        end
      end
      Width.new.update(255_u8)
      CRYSTAL
    rows.find { |row| row.subject == "Width#@small" }.try(&.list_of_suggestions).should eq(["UInt32"])
    rows.find { |row| row.subject == "Width#@larger" }.try(&.list_of_suggestions).should eq(["UInt64"])
    rows.find { |row| row.subject == "Width#@large" }.try(&.list_of_suggestions).should eq(["UInt64"])
    rows.find { |row| row.subject == "Width#@largest" }.try(&.list_of_suggestions).should eq(["UInt128"])
    rows.map(&.subject).should_not contain("Width#@unsigned")
  end

  it "groups like numeric unions and preserves the full domain at the last sign bit" do
    rows = worklist(<<-CRYSTAL)
      alias Count = Int32
      def strict_value(value : Count) : Count
        value
      end
      def unsigned(value)
        value
      end
      def promote(value)
        value
      end
      def widest(value)
        value
      end
      def impossible(value)
        value
      end
      def choose(flag)
        flag ? 1 : 2_i64
      end
      def combined(value)
        value
      end
      strict_value(1)
      unsigned(1_u8)
      unsigned(1_u16)
      promote(1_i8)
      promote(1_u8)
      widest(-1_i64)
      widest(1_u64)
      impossible(-1)
      impossible(1_u128)
      combined(1)
      combined(choose(true))
      CRYSTAL
    rows.map(&.subject).should_not contain("::strict_value")
    rows.find { |row| row.subject == "::unsigned" }.try(&.list_of_suggestions).should eq(["(UInt16)"])
    rows.find { |row| row.subject == "::promote" }.try(&.list_of_suggestions).should eq(["(Int16)"])
    rows.find { |row| row.subject == "::widest" }.try(&.list_of_suggestions).should eq(["(Int128)"])
    rows.find { |row| row.subject == "::combined" }.try(&.list_of_suggestions).should eq(["(Int64)"])
    fallback = rows.find { |row| row.subject == "::impossible" } || fail "Missing fallback"
    fallback.list_of_suggestions.should eq(["(Int32 | UInt128)"])
    fallback.copies_avoided.should eq(0)
  end

  it "keeps call-owned and captured block signatures apart" do
    rows = worklist(<<-CRYSTAL)
      def yielding(value)
        yield value
      end
      def captured(value, &block : Int32 -> Int32)
        block.call(1)
      end
      yielding(1) { |value| value }
      yielding(1_i64) { |value| value }
      captured(1) { |value| value }
      CRYSTAL
    owned = rows.find { |row| row.subject == "::yielding" } || fail "Missing yielding call"
    owned.list_of_signatures.join.should contain("[call-owned block]")
    owned.copies_avoided.should eq(0)
    captured = rows.find { |row| row.subject == "::captured" } || fail "Missing captured block"
    captured.list_of_signatures.join.should contain("&-> Int32")
  end

  it "retains a single loose block even with fully restricted arguments and return" do
    rows = worklist(<<-CRYSTAL)
      def run_block(value : Int32, &block) : Int32
        value
      end
      def run_yield(value : Int32) : Int32
        yield value
        value
      end
      run_block(1) { 42 }
      run_yield(1) { |value| value }
      CRYSTAL
    rows.map(&.subject).should eq(["::run_block", "::run_yield"])
    rows.map(&.typed_copies).should eq([1, 1])
  end

  it "requires an allocation and excludes bypasses of initialize and aliased fields" do
    rows = worklist(<<-CRYSTAL)
      class Counter
        @count : Int32 = 0
        def self.ping
          true
        end
      end
      class Session
        @tag : Int32?
        def initialize
          @tag = 1
        end
        def self.empty
          allocate
        end
      end
      class Address
        @count : Int32 = 0
        def slot
          pointerof(@count)
        end
      end
      class Ordinary
        @tag : Int32?
        def initialize
          @tag = 1
        end
      end
      Counter.ping
      Session.new
      Session.empty
      Address.new.slot
      Ordinary.new
      CRYSTAL
    subjects = rows.map(&.subject)
    subjects.should contain("Ordinary#@tag")
    subjects.should_not contain("Session#@tag")
    subjects.should_not contain("Counter#@count")
    subjects.should_not contain("Address#@count")
  end

  it "prints methods and fields by default and emits explicit unknown measurements in JSON" do
    with_tempfile("default.cr") do |path|
      File.write(path, METHODS_FOR_WORKLIST + "\nclass Sample\n @count : Int32 = 255\nend\nSample.new")
      command = [crystal, "tool", "type-worklist", path, "--prelude", "empty"]
      text = capture_result_within(command)
      text.should be_success
      text.output.should contain("::varied ")
      text.output.should contain("Sample#@count ")
      text.output.should contain("Int32, 8 -> 8 bytes, 16 -> 16 allocated | suggested UInt8")
      result = capture_result_within(command + ["--format", "json", "--scope", "all"])
      result.should be_success
      rows = Array(WorklistRow).from_json(result.output)
      rows.map(&.subject).should contain("::varied")
      rows.each do |row|
        row.instance_count.should be_nil
        row.llvm_functions_avoided.should be_nil
        row.code_bytes_avoided.should be_nil
      end
      result.output.should contain(%("instance_count":null))
      result.output.should contain(%("llvm_functions_avoided":null))
      result.output.should contain(%("code_bytes_avoided":null))
    end
  end
end
