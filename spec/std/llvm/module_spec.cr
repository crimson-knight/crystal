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

private WASI_EXCEPTION_TAG = ".tagtype __cpp_exception i32\n.globl __cpp_exception\n__cpp_exception:\n"

describe LLVM::Module do
  describe "#plan_partitions" do
    it "keeps a WASI exception tag in the first partition only" do
      mod = parse_ir_module(LLVM::Context.new, PARTITIONED_IR)
      mod.target = "wasm32-unknown-wasi"
      mod.append_inline_asm(WASI_EXCEPTION_TAG)
      mod.can_be_split?.should eq({{ !LibLLVM::IS_LT_170 }})
      plan = mod.plan_partitions(2, cluster_share: 1.0, import_instruction_limit: 64, import_depth: 4,
        local_import_instruction_limit: 64, wider_import_instruction_limit: 320, import_limit_decay: 0.7)
      {% if LibLLVM::IS_LT_170 %}
        plan.should be_nil
        mod.to_s.should contain("__cpp_exception:")
        next
      {% end %}
      fail "WASI exception tag prevented partitioning" unless plan
      begin
        first = LLVM::Module.parse(plan.part_bitcode(0), LLVM::Context.new)
        second = LLVM::Module.parse(plan.part_bitcode(1), LLVM::Context.new)
        first.to_s.should contain(".tagtype __cpp_exception i32")
        second.to_s.should_not contain("__cpp_exception")
        first.to_s.should contain("__cpp_exception:")
      ensure
        plan.dispose
      end
    end

    it "leaves tagged modules unchanged for ordinary splitting and island extraction" do
      mod = parse_ir_module(LLVM::Context.new, PARTITIONED_IR)
      mod.target = "wasm32-unknown-wasi"
      mod.append_inline_asm(WASI_EXCEPTION_TAG)
      original = mod.to_s
      mod.split_to_bitcode(2) { |_, _| fail "unexpected bitcode" }.should be_false
      mod.to_s.should eq(original)
      mod.split_off_island_to_bitcode(["aaa_root"], 64, 4).should be_nil
      mod.to_s.should eq(original)
    end

    context "at the boundary of the compiler's exception tag" do
      it "allows the exact tag on wasm32-wasi" do
        mod = parse_ir_module(LLVM::Context.new, PARTITIONED_IR)
        mod.target = "wasm32-unknown-wasi"
        mod.append_inline_asm(WASI_EXCEPTION_TAG)
        mod.can_be_split?.should eq({{ !LibLLVM::IS_LT_170 }})
      end
    end

    context "just past the boundary of the compiler's exception tag" do
      it "refuses one extra directive and a mismatched or missing target" do
        mod = parse_ir_module(LLVM::Context.new, PARTITIONED_IR)
        mod.append_inline_asm(WASI_EXCEPTION_TAG)
        mod.can_be_split?.should be_false
        mod.target = "wasm32-unknown-unknown"
        mod.can_be_split?.should be_false
        mod.target = "wasm64-unknown-wasi"
        mod.can_be_split?.should be_false
        mod.target = "wasm32-unknown-wasi"
        mod.can_be_split?.should eq({{ !LibLLVM::IS_LT_170 }})
        mod.append_inline_asm(".globl another\n")
        mod.can_be_split?.should be_false
        mod.plan_partitions(2, cluster_share: 1.0, import_instruction_limit: 64, import_depth: 4,
          local_import_instruction_limit: 64, wider_import_instruction_limit: 320, import_limit_decay: 0.7).should be_nil
      end
    end
  end
end
