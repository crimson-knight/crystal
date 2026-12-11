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

private def constant_table_ir(entry_count : Int32) : String
  entries = String.build do |io|
    entry_count.times do |i|
      io << "@entry_" << i << " = private constant i32 " << i << "\n"
    end
  end
  elements = Array.new(entry_count) { |i| "ptr @entry_#{i}" }.join(", ")

  <<-LLVM
    #{entries}
    @const_table = private constant [#{entry_count} x ptr] [#{elements}]
    @shared_counter = private global i32 0
    @pinned_used = private global i32 1
    @llvm.used = appending global [1 x ptr] [ptr @pinned_used], section "llvm.metadata"

    define i32 @aaa_root(ptr %slot, i64 %index) {
      %value = load i32, ptr %slot
      %c1 = add i32 %value, 1
      %c2 = mul i32 %c1, 3
      %c3 = sub i32 %c2, 7
      %c4 = xor i32 %c3, 11
      %c5 = add i32 %c4, 13
      %c6 = mul i32 %c5, 17
      %c7 = sub i32 %c6, 19
      %c8 = xor i32 %c7, 23
      %elem_ptr = getelementptr inbounds [#{entry_count} x ptr], ptr @const_table, i64 0, i64 %index
      %entry_ptr = load ptr, ptr %elem_ptr
      %entry_val = load i32, ptr %entry_ptr
      %count = load i32, ptr @shared_counter
      %sum = add i32 %c8, %entry_val
      %out = add i32 %sum, %count
      ret i32 %out
    }

    define i32 @zzz_root(ptr %slot, i64 %index) {
      %value = load i32, ptr %slot
      %c1 = add i32 %value, 2
      %c2 = mul i32 %c1, 5
      %c3 = sub i32 %c2, 9
      %c4 = xor i32 %c3, 13
      %c5 = add i32 %c4, 15
      %c6 = mul i32 %c5, 19
      %c7 = sub i32 %c6, 21
      %c8 = xor i32 %c7, 25
      %elem_ptr = getelementptr inbounds [#{entry_count} x ptr], ptr @const_table, i64 0, i64 %index
      %entry_ptr = load ptr, ptr %elem_ptr
      %entry_val = load i32, ptr %entry_ptr
      %count = load i32, ptr @shared_counter
      %sum = add i32 %c8, %entry_val
      %out = add i32 %sum, %count
      ret i32 %out
    }
    LLVM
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

    it "copies constant tables up to 32 distinct global references, skips larger tables, keeps their sole-parent children with them, and balances shared globals off part 0" do
      # Exact edge (32 distinct global references): copied as available_externally.
      edge_context = LLVM::Context.new
      edge_mod = parse_ir_module(edge_context, constant_table_ir(32))
      edge_plan = edge_mod.plan_partitions(2, cluster_share: 1.0, import_instruction_limit: 64, import_depth: 4,
        local_import_instruction_limit: 64, wider_import_instruction_limit: 320, import_limit_decay: 0.7)
      fail "the 32-entry module was not split" unless edge_plan
      begin
        first_ctx = LLVM::Context.new
        second_ctx = LLVM::Context.new
        first_part = edge_plan.load_part(0, first_ctx)[0].to_s
        second_part = edge_plan.load_part(1, second_ctx)[0].to_s

        first_part.should contain("available_externally hidden constant [32 x ptr]")
        first_part.should contain("@llvm.used = appending global")
        first_part.should contain("external hidden global i32")
        second_part.should contain("hidden constant [32 x ptr]")
        second_part.should contain("hidden global i32 0")
        second_part.should_not contain("@llvm.used =")
      ensure
        edge_plan.dispose
      end

      # One step outside (33 distinct global references): left as external
      # declaration in part 0; home and sole-parent children stay in part 1.
      large_context = LLVM::Context.new
      large_mod = parse_ir_module(large_context, constant_table_ir(33))
      large_plan = large_mod.plan_partitions(2, cluster_share: 1.0, import_instruction_limit: 64, import_depth: 4,
        local_import_instruction_limit: 64, wider_import_instruction_limit: 320, import_limit_decay: 0.7)
      fail "the 33-entry module was not split" unless large_plan
      begin
        first_ctx = LLVM::Context.new
        second_ctx = LLVM::Context.new
        first_part = large_plan.load_part(0, first_ctx)[0].to_s
        second_part = large_plan.load_part(1, second_ctx)[0].to_s

        first_part.should contain("external hidden constant [33 x ptr]")
        first_part.should_not contain("available_externally hidden constant [33 x ptr]")
        first_part.should_not contain("@entry_0")
        first_part.should contain("@llvm.used = appending global")
        second_part.should contain("hidden constant [33 x ptr]")
        second_part.should contain("@entry_0 = private constant i32 0")
        second_part.should contain("@entry_32 = private constant i32 32")
        second_part.should_not contain("@llvm.used =")
      ensure
        large_plan.dispose
      end
    end

    it "materializes each partition directly via #load_part with the exact IR and BLAKE3 hash of #part_bitcode, and rejects invalid indices or disposed plans" do
      context = LLVM::Context.new
      mod = parse_ir_module(context, PARTITIONED_IR)
      plan = mod.plan_partitions(2, cluster_share: 1.0, import_instruction_limit: 64, import_depth: 4,
        local_import_instruction_limit: 64, wider_import_instruction_limit: 320, import_limit_decay: 0.7)
      fail "the module was not split" unless plan
      begin
        2.times do |index|
          direct_ctx = LLVM::Context.new
          parsed_ctx = LLVM::Context.new
          direct_mod, direct_hash = plan.load_part(index, direct_ctx)

          bitcode = plan.part_bitcode(index)
          expected_hash = LLVM::Blake3.hexdigest(bitcode.to_slice)
          parsed_mod = LLVM::Module.parse(bitcode, parsed_ctx)
          bitcode.dispose

          direct_hash.should eq(expected_hash)
          direct_mod.to_s.should eq(parsed_mod.to_s)

          unhashed_ctx = LLVM::Context.new
          unhashed_mod, unhashed_digest = plan.load_part(index, unhashed_ctx, hashes: false)
          unhashed_digest.should be_nil
          unhashed_mod.to_s.should eq(parsed_mod.to_s)
        end

        invalid_ctx = LLVM::Context.new
        expect_raises(ArgumentError) { plan.load_part(-1, invalid_ctx) }
        expect_raises(Exception, /no such release partition/) { plan.load_part(2, invalid_ctx) }
      ensure
        plan.dispose
      end

      disposed_ctx = LLVM::Context.new
      expect_raises(Exception, /disposed/) { plan.load_part(0, disposed_ctx) }
    end
  end
end
