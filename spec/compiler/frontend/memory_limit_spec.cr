require "../spec_helper"
require "../../../src/compiler/crystal/frontend/memory_limit"

# The message `FrontendMemoryLimit.bytes` refuses *value* with.
private def limit_refusal_of(value : String) : String
  "Invalid --memory-limit: #{value.inspect} (a whole number of bytes from 1 to #{LibC::SizeT::MAX})"
end

describe Crystal::FrontendMemoryLimit do
  describe ".bytes" do
    it "takes 1 as the smallest limit and refuses 0" do
      Crystal::FrontendMemoryLimit.bytes("1").should eq(1_u64)
      expect_raises(Crystal::Error, limit_refusal_of("0")) do
        Crystal::FrontendMemoryLimit.bytes("0")
      end
    end

    it "takes the largest size the collector holds (LibC::SizeT::MAX) and refuses one more" do
      largest = LibC::SizeT::MAX.to_s
      one_more = (LibC::SizeT::MAX.to_u128 + 1).to_s
      Crystal::FrontendMemoryLimit.bytes(largest).should eq(LibC::SizeT::MAX)
      expect_raises(Crystal::Error, limit_refusal_of(one_more)) do
        Crystal::FrontendMemoryLimit.bytes(one_more)
      end
    end

    it "refuses -1, a size with a unit (1G) and a fraction (1.5)" do
      %w[-1 1G 1.5].each do |value|
        expect_raises(Crystal::Error, limit_refusal_of(value)) do
          Crystal::FrontendMemoryLimit.bytes(value)
        end
      end
    end
  end
end

describe Crystal::FrontendMemoryLimit do
  describe ".request_bytes" do
    it "returns the requested size as a wasm32 word" do
      limit = Crystal::FrontendMemoryLimit.request_bytes("1")
      limit.should be_a(UInt32)
      limit.should eq(1_u32)
    end

    context "at the boundary of a browser request" do
      it "accepts a reset and the largest positive cap" do
        Crystal::FrontendMemoryLimit.request_bytes("0").should eq(0_u32)
        Crystal::FrontendMemoryLimit.request_bytes("4294967295").should eq(UInt32::MAX)
      end
    end

    context "just past the boundary of one word" do
      it "retains the original invalid text" do
        {"-1", "4294967296", "", "1M", "1.5", "NaN", "9223372036854775808", "-9223372036854775809"}.each do |text|
          message = "memory_limit_bytes must be between 0 and 4294967295, got #{text}"
          error = expect_raises(Crystal::Error, message) { Crystal::FrontendMemoryLimit.request_bytes(text) }
          error.message.should eq(message)
        end
      end
    end
  end

  describe ".validation_error" do
    it "accepts the smallest positive request" do
      Crystal::FrontendMemoryLimit.validation_error(1_i64).should be_nil
    end

    context "at the boundary of a wasm32 word" do
      it "accepts zero and the largest heap size before narrowing" do
        Crystal::FrontendMemoryLimit.validation_error(0_i64).should be_nil
        Crystal::FrontendMemoryLimit.validation_error(4_294_967_295_i64).should be_nil
      end
    end

    context "just past the boundary of a wasm32 word" do
      it "reports negative and overflowing signed input" do
        {-1_i64, 4_294_967_296_i64, Int64::MIN, Int64::MAX}.each do |bytes|
          error = Crystal::FrontendMemoryLimit.validation_error(bytes)
          error.should_not be_nil
          error.should eq("memory_limit_bytes must be between 0 and 4294967295, got #{bytes}")
        end
      end
    end
  end

  describe ".heap_exceeds_limit?" do
    it "admits an uncapped heap and a budget above the current heap" do
      Crystal::FrontendMemoryLimit.heap_exceeds_limit?(0_u64).should be_false
      Crystal::FrontendMemoryLimit.heap_exceeds_limit?(UInt64::MAX).should be_false
    end

    context "at the boundary of the current reservation" do
      it "admits the exact heap size without changing the active callback" do
        original = Crystal::FrontendMemoryLimit::LibGCLimit.get_oom_fn
        bytes = Crystal::GCTuning.full_heap_bytes
        exceeded = Crystal::FrontendMemoryLimit.heap_exceeds_limit?(bytes)
        bytes.should be > 1_u64
        exceeded.should be_false
        Crystal::FrontendMemoryLimit::LibGCLimit.get_oom_fn.pointer.should eq(original.pointer)
      end
    end

    context "just past the boundary of the current reservation" do
      it "detects a one-byte shortfall and accepts zero as a reset" do
        bytes = Crystal::GCTuning.full_heap_bytes
        Crystal::FrontendMemoryLimit.heap_exceeds_limit?(bytes - 1_u64).should be_true
        Crystal::FrontendMemoryLimit.heap_exceeds_limit?(1_u64).should be_true
        Crystal::FrontendMemoryLimit.heap_exceeds_limit?(0_u64).should be_false
      end
    end
  end

  describe ".apply" do
    it "retains the first host callback through a change of cap" do
      original = Crystal::FrontendMemoryLimit::LibGCLimit.get_oom_fn
      Crystal::FrontendMemoryLimit.apply(4_294_967_295_i64)
      active = Crystal::FrontendMemoryLimit::LibGCLimit.get_oom_fn
      active.pointer.should_not eq(original.pointer)
      Crystal::FrontendMemoryLimit.apply(4_294_967_294_i64)
      Crystal::FrontendMemoryLimit::LibGCLimit.get_oom_fn.pointer.should eq(active.pointer)
      Crystal::FrontendMemoryLimit.reset
      Crystal::FrontendMemoryLimit::LibGCLimit.get_oom_fn.pointer.should eq(original.pointer)
    ensure
      Crystal::FrontendMemoryLimit.reset
    end

    context "at the boundary of a live native cap" do
      it "resets a native limit with a signed browser zero" do
        original = Crystal::FrontendMemoryLimit::LibGCLimit.get_oom_fn
        Crystal::FrontendMemoryLimit.apply(4_294_967_295_u64)
        Crystal::FrontendMemoryLimit::LibGCLimit.get_oom_fn.pointer.should_not eq(original.pointer)
        Crystal::FrontendMemoryLimit.apply(0_i64)
        Crystal::FrontendMemoryLimit::LibGCLimit.get_oom_fn.pointer.should eq(original.pointer)
      ensure
        Crystal::FrontendMemoryLimit.reset
      end
    end

    context "just past the boundary of a valid replacement" do
      it "keeps the active handler until reset after refusing either neighbor" do
        original = Crystal::FrontendMemoryLimit::LibGCLimit.get_oom_fn
        Crystal::FrontendMemoryLimit.apply(4_294_967_295_i64)
        active = Crystal::FrontendMemoryLimit::LibGCLimit.get_oom_fn
        {-1_i64, 4_294_967_296_i64}.each do |bytes|
          expect_raises(ArgumentError, "memory_limit_bytes must be between 0 and 4294967295, got #{bytes}") do
            Crystal::FrontendMemoryLimit.apply(bytes)
          end
          Crystal::FrontendMemoryLimit::LibGCLimit.get_oom_fn.pointer.should eq(active.pointer)
        end
        Crystal::FrontendMemoryLimit.reset
        Crystal::FrontendMemoryLimit::LibGCLimit.get_oom_fn.pointer.should eq(original.pointer)
      ensure
        Crystal::FrontendMemoryLimit.reset
      end
    end
  end

  describe ".reset" do
    it "restores the host handler each time a new limit ends" do
      original = Crystal::FrontendMemoryLimit::LibGCLimit.get_oom_fn
      {4_294_967_295_i64, 4_294_967_294_i64}.each do |bytes|
        Crystal::FrontendMemoryLimit.apply(bytes)
        Crystal::FrontendMemoryLimit::LibGCLimit.get_oom_fn.pointer.should_not eq(original.pointer)
        Crystal::FrontendMemoryLimit.reset
        Crystal::FrontendMemoryLimit::LibGCLimit.get_oom_fn.pointer.should eq(original.pointer)
      end
    ensure
      Crystal::FrontendMemoryLimit.reset
    end

    it "permits heap growth past a released cap only after reset or zero" do
      if action = ENV["CRYSTAL_SPEC_FRONTEND_LIMIT_TRANSITION"]?
        # Run each transition in a fresh process. The active cap deliberately
        # terminates this child from the collector's allocation handler.
        before = Crystal::GCTuning.full_heap_bytes
        limit = before + 4_194_304_u64
        Crystal::FrontendMemoryLimit.apply(limit)
        Crystal::GCTuning.full_heap_bytes.should be <= limit
        STDOUT.puts "installed frontend limit"
        STDOUT.flush
        case action
        when "reset" then Crystal::FrontendMemoryLimit.reset
        when "zero"  then Crystal::FrontendMemoryLimit.apply(0_u64)
        when "hold"  then nil
        else              fail "unexpected frontend heap transition"
        end
        block = Bytes.new((limit + 1_u64).to_u32, 0x2a_u8)
        Crystal::GCTuning.full_heap_bytes.should be > limit
        block.last.should eq(0x2a_u8)
        STDOUT.puts "grew past frontend limit"
      else
        executable = Process.executable_path || PROGRAM_NAME
        {"hold", "reset", "zero"}.each do |transition|
          output = IO::Memory.new
          errors = IO::Memory.new
          status = Process.run(executable, ["--example", "permits heap growth past a released cap"],
            env: {"CRYSTAL_SPEC_FRONTEND_LIMIT_TRANSITION" => transition}, output: output, error: errors)
          output.to_s.should contain("installed frontend limit")
          if transition == "hold"
            status.exit_code.should eq(3)
            errors.to_s.should contain("Error: out of memory: the type check needs more than the memory limit (--memory-limit)")
            output.to_s.should_not contain("grew past frontend limit")
          else
            status.exit_code.should eq(0)
            output.to_s.should contain("grew past frontend limit")
          end
        end
      end
    end

    context "at the boundary of an absent limit" do
      it "keeps the current callback through repeated resets" do
        original = Crystal::FrontendMemoryLimit::LibGCLimit.get_oom_fn
        Crystal::FrontendMemoryLimit.apply(0_u64)
        Crystal::FrontendMemoryLimit.reset
        Crystal::FrontendMemoryLimit::LibGCLimit.get_oom_fn.pointer.should eq(original.pointer)
      end
    end

    context "just past the boundary of a released limit" do
      it "keeps the host handler when the next request is invalid" do
        original = Crystal::FrontendMemoryLimit::LibGCLimit.get_oom_fn
        Crystal::FrontendMemoryLimit.reset
        expect_raises(ArgumentError, "memory_limit_bytes must be between 0 and 4294967295, got -1") do
          Crystal::FrontendMemoryLimit.apply(-1_i64)
        end
        Crystal::FrontendMemoryLimit::LibGCLimit.get_oom_fn.pointer.should eq(original.pointer)
      ensure
        Crystal::FrontendMemoryLimit.reset
      end
    end
  end
end
