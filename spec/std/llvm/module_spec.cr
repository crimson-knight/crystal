require "spec"
require "llvm"

describe LLVM::Module do
  describe "#sort_by_name" do
    it "orders the global variables by name, definitions before declarations" do
      context = LLVM::Context.new
      mod = context.new_module("sorted_globals")
      mod.globals.add(context.int32, "zeta_type_id")
      mod.globals.add(context.int32, "omega_counter").initializer = context.int32.const_int(7)
      mod.globals.add(context.int32, "alpha_type_id")
      mod.globals.add(context.int32, "beta_counter").initializer = context.int32.const_int(3)

      mod.sort_by_name

      list_of_names = mod.to_s.lines.compact_map { |line| line.match(/^@(\w+) =/).try(&.[1]) }
      list_of_names.should eq(%w(beta_counter omega_counter alpha_type_id zeta_type_id))
    end

    it "orders the functions by name, definitions before declarations" do
      context = LLVM::Context.new
      mod = context.new_module("sorted_functions")
      function_type = LLVM::Type.function([] of LLVM::Type, context.void)
      list_of_definitions = %w(zeta_init alpha_init).map { |name| mod.functions.add(name, function_type) }
      mod.functions.add("callee_declared", function_type)
      list_of_definitions.each do |function|
        builder = context.new_builder
        builder.position_at_end(function.basic_blocks.append)
        builder.ret
      end
      mod.functions.add("another_declared", function_type)

      mod.sort_by_name

      list_of_names = mod.to_s.lines.compact_map { |line| line.match(/^(?:define|declare) void @(\w+)/).try(&.[1]) }
      list_of_names.should eq(%w(alpha_init zeta_init another_declared callee_declared))
    end
  end
end

# An unoptimized module of two clusters: `aaa_root` alone, and `zzz_root` with
# `zzz_wrapper` (called from both roots) and its private helper `zzz_helper`
# (called by `zzz_wrapper` alone). Split in two, `aaa_root` is the first part.
private PARTITIONED_IR = <<-LLVM
  define void @aaa_root(ptr %slot) {
    %value = load i32, ptr %slot
    %first = add i32 %value, 1
    %second = mul i32 %first, 3
    %third = sub i32 %second, 7
    %fourth = xor i32 %third, 11
    %fifth = add i32 %fourth, 13
    %sixth = mul i32 %fifth, 17
    %seventh = sub i32 %sixth, 19
    %eighth = xor i32 %seventh, 23
    %ninth = add i32 %eighth, 29
    %tenth = mul i32 %ninth, 31
    store i32 %tenth, ptr %slot
    call void @zzz_wrapper(ptr %slot, i32 1)
    ret void
  }

  define void @zzz_root(ptr %slot) {
    call void @zzz_wrapper(ptr %slot, i32 2)
    ret void
  }

  define internal void @zzz_wrapper(ptr %slot, i32 %step) {
    call void @zzz_helper(ptr %slot, i32 %step)
    ret void
  }

  define internal void @zzz_helper(ptr %slot, i32 %step) {
    %value = load i32, ptr %slot
    %next = add i32 %value, %step
    store i32 %next, ptr %slot
    ret void
  }
  LLVM

# Like `PARTITIONED_IR`, but both roots call a `weak`, a `linkonce` and an
# ordinary external callee of the second partition. The linker may replace a
# weak or linkonce function with another definition, so a copy of it must
# not be optimized into the caller.
private INTERPOSABLE_IR = <<-LLVM
  define void @aaa_root(ptr %slot) {
    %value = load i32, ptr %slot
    %first = add i32 %value, 1
    %second = mul i32 %first, 3
    %third = sub i32 %second, 7
    %fourth = xor i32 %third, 11
    %fifth = add i32 %fourth, 13
    %sixth = mul i32 %fifth, 17
    %seventh = sub i32 %sixth, 19
    %eighth = xor i32 %seventh, 23
    %ninth = add i32 %eighth, 29
    %tenth = mul i32 %ninth, 31
    store i32 %tenth, ptr %slot
    call void @zzz_weak(ptr %slot)
    call void @zzz_linkonce(ptr %slot)
    call void @zzz_strong(ptr %slot)
    ret void
  }

  define void @zzz_root(ptr %slot) {
    call void @zzz_weak(ptr %slot)
    call void @zzz_linkonce(ptr %slot)
    call void @zzz_strong(ptr %slot)
    ret void
  }

  define weak void @zzz_weak(ptr %slot) {
    store i32 1, ptr %slot
    ret void
  }

  define linkonce void @zzz_linkonce(ptr %slot) {
    store i32 2, ptr %slot
    ret void
  }

  define void @zzz_strong(ptr %slot) {
    store i32 3, ptr %slot
    ret void
  }
  LLVM

private def parse_ir_module(context : LLVM::Context, source : String) : LLVM::Module
  ir_file = File.tempfile("partitioned", ".ll", &.print(source))
  context.parse_ir(LLVM::MemoryBuffer.from_file(ir_file.path))
ensure
  ir_file.try(&.delete)
end

describe LLVM::Module do
  describe "#plan_partitions" do
    it "copies a small callee of another partition as a local function, together with its private helper" do
      context = LLVM::Context.new
      mod = parse_ir_module(context, PARTITIONED_IR)
      plan = mod.plan_partitions(2, cluster_share: 1.0, import_instruction_limit: 64, import_depth: 4,
        local_import_instruction_limit: 64, wider_import_instruction_limit: 320, import_limit_decay: 0.7)
      fail "the module was not split" unless plan
      begin
        list_of_part_texts = Array.new(2) do |index|
          part_context = LLVM::Context.new
          LLVM::Module.parse(plan.part_bitcode(index), part_context).to_s
        end
        first_part, second_part = list_of_part_texts

        first_part.should contain("define void @aaa_root(")
        first_part.should contain("define internal void @zzz_wrapper(")
        first_part.should contain("define internal void @zzz_helper(")
        first_part.should_not contain("define void @zzz_root(")

        second_part.should contain("define void @zzz_root(")
        second_part.should contain("define internal void @zzz_wrapper(")
        second_part.should contain("define internal void @zzz_helper(")
        second_part.should_not contain("@aaa_root(")
      ensure
        plan.dispose
      end
    end

    it "copies no weak or linkonce callee of another partition, which the linker may replace" do
      context = LLVM::Context.new
      mod = parse_ir_module(context, INTERPOSABLE_IR)
      plan = mod.plan_partitions(2, cluster_share: 1.0, import_instruction_limit: 64, import_depth: 4,
        local_import_instruction_limit: 64, wider_import_instruction_limit: 320, import_limit_decay: 0.7)
      fail "the module was not split" unless plan
      begin
        list_of_part_texts = Array.new(2) do |index|
          part_context = LLVM::Context.new
          LLVM::Module.parse(plan.part_bitcode(index), part_context).to_s
        end
        first_part, second_part = list_of_part_texts

        first_part.should contain("define void @aaa_root(")
        first_part.should contain("declare void @zzz_weak(")
        first_part.should contain("declare void @zzz_linkonce(")
        first_part.should_not contain("define internal void @zzz_weak(")
        first_part.should_not contain("define internal void @zzz_linkonce(")
        first_part.should_not contain("define available_externally void @zzz_weak(")
        first_part.should_not contain("define available_externally void @zzz_linkonce(")
        # The ordinary callee is copied, so the split did look for copies.
        first_part.should contain("define internal void @zzz_strong(")

        second_part.should contain("define weak void @zzz_weak(")
        second_part.should contain("define linkonce void @zzz_linkonce(")
        second_part.should contain("define void @zzz_strong(")
      ensure
        plan.dispose
      end
    end
  end
end

private def with_batch_module(&) : Nil
  LLVM.init_native_target
  triple = LLVM.default_target_triple
  target = LLVM::Target.from_triple(triple).create_target_machine(triple)
  context = LLVM::Context.new
  begin
    mod = parse_ir_module(context, <<-LLVM)
        declare void @external()
        define i32 @first(i32 %x) {
          %a = add i32 %x, 0
          ret i32 %a
        }
        define i32 @second(i32 %y) {
          %b = add i32 %y, 0
          ret i32 %b
        }
        LLVM
    yield mod, target
  ensure
    context.dispose
    target.dispose
  end
end

describe LLVM::Module do
  describe "#run_function_passes_in_batches" do
    context "at the boundary" do
      {% unless LibLLVM::IS_LT_170 %}
        it "optimizes every definition across single-function batches" do
          with_batch_module do |mod, target|
            mod.run_function_passes_in_batches("instcombine", target, batch_size: 1_u32).should eq(LLVM::Module::BatchResult.new(2, 1, 1))
            mod.to_s.should contain("ret i32 %x")
            mod.to_s.should contain("ret i32 %y")
            mod.to_s.should contain("declare void @external()")
          end
        end
      {% end %}
    end

    {% unless LibLLVM::IS_LT_170 %}
      it "leaves an empty selection alone and optimizes only selected definitions by default" do
        with_batch_module do |mod, target|
          original = mod.to_s
          mod.run_function_passes_in_batches("instcombine", target, list_of_functions: [] of LLVM::Function).should eq(LLVM::Module::BatchResult.new(0, 0, 0))
          mod.to_s.should eq(original)
          mod.run_function_passes_in_batches("instcombine", target,
            list_of_functions: [mod.functions["external"], mod.functions["first"]])
          mod.to_s.should contain("ret i32 %x")
          mod.to_s.should contain("add i32 %y, 0")
        end
      end
    {% end %}

    context "just past the boundary" do
      [0_i64, -1_i64].each do |size|
        it "rejects batch size #{size} before unsigned conversion" do
          with_batch_module do |mod, target|
            expect_raises(ArgumentError, "batch_size must be at least 1, got #{size}") do
              mod.run_function_passes_in_batches("instcombine", target, size)
            end
          end
        end
      end
    end

    {% unless LibLLVM::IS_LT_170 %}
      it "clears at the trigger and after a partial batch, skipping declarations" do
        with_batch_module do |mod, target|
          first = mod.functions["first"]
          second = mod.functions["second"]
          functions = [first, mod.functions["external"], second, first]
          mod.run_function_passes_in_batches("require<domtree>", target, 2_u32, list_of_functions: functions).should eq(LLVM::Module::BatchResult.new(2, 2, 1))
          mod.run_function_passes_in_batches("require<domtree>", target, UInt32::MAX).should eq(LLVM::Module::BatchResult.new(1, 2, 2))
          mod.functions["first"].to_unsafe.should eq(first.to_unsafe)
          mod.functions["second"].to_unsafe.should eq(second.to_unsafe)
        end
      end
    {% end %}

    it "refuses one more than the LLVM unsigned batch limit before running the pipeline" do
      with_batch_module do |mod, target|
        original = mod.to_s
        expect_raises(ArgumentError, "batch_size must be at most 4294967295, got 4294967296") do
          mod.run_function_passes_in_batches("instcombine", target, 4_294_967_296_i64)
        end
        mod.to_s.should eq(original)
      end
    end

    {% unless LibLLVM::IS_LT_170 %}
      it "clears the loop manager before releasing its function proxy" do
        with_batch_module do |_, target|
          context = LLVM::Context.new
          begin
            loop_mod = parse_ir_module(context, <<-LLVM)
              define i32 @count(i32 %n) {
              entry:
                br label %loop
              loop:
                %i = phi i32 [0, %entry], [%next, %loop]
                %next = add i32 %i, 1
                %done = icmp eq i32 %next, %n
                br i1 %done, label %exit, label %loop
              exit:
                ret i32 %next
              }
              LLVM
            loop_mod.run_function_passes_in_batches("loop(require<iv-users>)", target, 1_u32).should eq(LLVM::Module::BatchResult.new(1, 1, 1))
            loop_mod.to_s.should contain("ret i32 %next")
          ensure
            context.dispose
          end
        end
      end
    {% end %}

    it "reports the offending pass or the LLVM version requirement" do
      expected = {{ LibLLVM::IS_LT_170 }} ? "batched function passes need LLVM 17 or later" : "invalid-batch-pass"
      with_batch_module do |mod, target|
        expect_raises(ArgumentError, expected) do
          mod.run_function_passes_in_batches("invalid-batch-pass", target)
        end
      end
    end
  end
end
