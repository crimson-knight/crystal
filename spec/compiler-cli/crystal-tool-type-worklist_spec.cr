require "./spec_helper"
require "json"

private struct WorklistRow
  include JSON::Serializable

  getter subject : String
  getter file : String
  getter line : UInt32
  getter scope : String
  getter typed_copies : UInt32
  getter receiver_count : UInt32
  getter participating_copies : UInt32
  getter copies_avoided : UInt32
  getter signatures : Array(String)
  getter suggested : Array(String)
  getter instance_bytes : UInt64?
  getter narrowed_bytes : UInt64?
  getter allocated_bytes : UInt64?
  getter narrowed_allocated_bytes : UInt64?
end

private def worklist(source : String, flags = [] of String) : Array(WorklistRow)
  with_tempfile("worklist.cr") do |path|
    File.write(path, source)
    result = capture_result_within([crystal, "tool", "type-worklist", path, "--format", "json", "--scope", "app", "--prelude", "empty"] + flags)
    result.should be_success
    Array(WorklistRow).from_json(result.output)
  end
end

private METHODS_FOR_WORKLIST = <<-CRYSTAL
  def single(x)
    x
  end

  def varied(x)
    x
  end

  single(3)
  varied(1)
  varied(2_i64)
  varied(3)
  CRYSTAL

describe "crystal tool type-worklist" do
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
    first.signatures.size.should eq(2)
    first.signatures.join.should contain("Int32")
    first.signatures.join.should contain("Int64")
    first.suggested.should eq(["(Int64)"])
    second.typed_copies.should eq(1)
    second.copies_avoided.should eq(0)
    second.suggested.should eq(["(Int32)"])
  end

  it "limits the sorted result at zero, one, above the row count and UInt32::MAX" do
    worklist(METHODS_FOR_WORKLIST, ["--top", "0"]).should be_empty
    worklist(METHODS_FOR_WORKLIST, ["--top", "1"]).map(&.subject).should eq(["::varied"])
    worklist(METHODS_FOR_WORKLIST, ["--top", "3"]).size.should eq(2)
    worklist(METHODS_FOR_WORKLIST, ["--top", "4294967295"]).size.should eq(2)
  end

  it "rejects negative, fractional, missing and overflowing limits and invalid scope and format" do
    with_tempfile("invalid.cr") do |path|
      File.write(path, METHODS_FOR_WORKLIST)
      ["-1", "1.5", "4294967296"].each do |value|
        result = capture_result_within([crystal, "tool", "type-worklist", path, "--top", value])
        result.should be_failure
        result.error.should contain("Invalid --top")
      end
      ["--scope", "--format", "--top"].each do |flag|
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
      missing.error.should contain("FILE")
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
    rows.select { |row| row.subject == "::keyed" }.sum(&.copies_avoided).should eq(0)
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
    tag.suggested.should eq(["Int32"])
    tag.line.should eq(2)
    count = rows.find { |row| row.subject == "Sample#@count" } || fail "Missing bounded count"
    count.suggested.should eq(["UInt8"])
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
        field.try(&.suggested).should eq([expected])
      else
        field.should be_nil
      end
    end
  end
end
