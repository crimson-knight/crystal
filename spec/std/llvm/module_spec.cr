require "spec"
require "file_utils"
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

private def part0_only_large_table_ir(entry_count : Int32) : String
  entries = String.build do |io|
    entry_count.times do |i|
      io << "@entry_" << i << " = private constant i32 " << i << "\n"
    end
  end
  elements = Array.new(entry_count) { |i| "ptr @entry_#{i}" }.join(", ")

  <<-LLVM
    #{entries}
    @const_table = private constant [#{entry_count} x ptr] [#{elements}]

    define i32 @aaa_root(ptr %slot, i64 %index) {
      %value = load i32, ptr %slot
      %c1 = add i32 %value, 1
      %c2 = mul i32 %c1, 3
      %c3 = sub i32 %c2, 7
      %c4 = xor i32 %c3, 11
      %c5 = add i32 %c4, 13
      %c6 = mul i32 %c5, 17
      %elem_ptr = getelementptr inbounds [#{entry_count} x ptr], ptr @const_table, i64 0, i64 %index
      %entry_ptr = load ptr, ptr %elem_ptr
      %entry_val = load i32, ptr %entry_ptr
      %out = add i32 %c6, %entry_val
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
      %c7 = add i32 %c6, 21
      %c8 = xor i32 %c7, 25
      ret i32 %c8
    }
    LLVM
end

private def excluded_linkage_ir(global_defs : String, zzz_load_ir : String) : String
  <<-LLVM
    #{global_defs}
    @plain_movable = internal global i32 5

    define i32 @aaa_root(ptr %slot) {
      %value = load i32, ptr %slot
      %c1 = add i32 %value, 1
      %c2 = mul i32 %c1, 3
      %c3 = sub i32 %c2, 7
      %c4 = xor i32 %c3, 11
      %c5 = add i32 %c4, 13
      %c6 = mul i32 %c5, 17
      ret i32 %c6
    }

    define i32 @zzz_root(ptr %slot) {
      %value = load i32, ptr %slot
      %c1 = add i32 %value, 2
      %c2 = mul i32 %c1, 5
      %c3 = sub i32 %c2, 9
      %c4 = xor i32 %c3, 13
      %c5 = add i32 %c4, 15
      %c6 = mul i32 %c5, 19
      %plain = load i32, ptr @plain_movable
      #{zzz_load_ir}
      %t = add i32 %c6, %plain
      %out = add i32 %t, %loaded
      ret i32 %out
    }
    LLVM
end

private def three_part_shared_globals_ir(*, include_extra_global : Bool = false) : String
  extra_decl = include_extra_global ? "@extra_shared_zero = global i32 33\n" : ""
  extra_load = include_extra_global ? "  %extra = load i32, ptr @extra_shared_zero\n  %with_extra = add i32 %sum, %extra\n" : ""
  ret_value = include_extra_global ? "%with_extra" : "%sum"

  <<-LLVM
    #{extra_decl}@shared_gamma = global i32 11
    @shared_alpha = global i32 22
    @chain_leaf = private global i32 7
    @chain_mid = private global ptr @chain_leaf
    @chain_root = private global ptr @chain_mid

    define i32 @aaa_root(ptr %slot) {
      %value = load i32, ptr %slot
      %c1 = add i32 %value, 1
      %c2 = mul i32 %c1, 3
      %c3 = sub i32 %c2, 7
      %c4 = xor i32 %c3, 11
      %c5 = add i32 %c4, 13
      %c6 = mul i32 %c5, 17
      %g = load i32, ptr @shared_gamma
      %a = load i32, ptr @shared_alpha
      %t = add i32 %c6, %g
      %sum = add i32 %t, %a
    #{extra_load}  ret i32 #{ret_value}
    }

    define i32 @mmm_root(ptr %slot) {
      %value = load i32, ptr %slot
      %c1 = add i32 %value, 2
      %c2 = mul i32 %c1, 5
      %c3 = sub i32 %c2, 9
      %c4 = xor i32 %c3, 13
      %c5 = add i32 %c4, 15
      %c6 = mul i32 %c5, 19
      %g = load i32, ptr @shared_gamma
      %a = load i32, ptr @shared_alpha
      %t = add i32 %c6, %g
      %sum = add i32 %t, %a
    #{extra_load}  ret i32 #{ret_value}
    }

    define i32 @zzz_root(ptr %slot) {
      %value = load i32, ptr %slot
      %c1 = add i32 %value, 4
      %c2 = mul i32 %c1, 7
      %c3 = sub i32 %c2, 11
      %c4 = xor i32 %c3, 17
      %c5 = add i32 %c4, 19
      %c6 = mul i32 %c5, 23
      %g = load i32, ptr @shared_gamma
      %a = load i32, ptr @shared_alpha
      %mid = load ptr, ptr @chain_root
      %leaf = load ptr, ptr %mid
      %leaf_val = load i32, ptr %leaf
      %t1 = add i32 %c6, %g
      %t2 = add i32 %t1, %a
      %sum = add i32 %t2, %leaf_val
    #{extra_load}  ret i32 #{ret_value}
    }
    LLVM
end

private def load_part_ir(plan : LLVM::PartitionPlan, index : Int32) : String
  context, mod, _ = plan.load_part(index)
  mod.to_s
ensure
  context.try(&.dispose)
end

private def discardable_comdat_chain_ir(*, with_comdat : Bool) : String
  comdat_decl = with_comdat ? "$group = comdat any\n" : ""
  comdat_attr = with_comdat ? ", comdat($group)" : ""

  # No independently live peer in part 0: `@outer_chain -> @outer -> @member -> @leaf`
  # is only referenced by `@zzz_root` in part 1. Keeping `@outer_chain` and `@outer`
  # in part 0 alongside discardable `@member` prevents `-O3` from discarding `@member`.
  <<-LLVM
    #{comdat_decl}@leaf = private global i32 42
    @member = linkonce_odr global ptr @leaf#{comdat_attr}
    @outer = global ptr @member
    @outer_chain = global ptr @outer

    define i32 @aaa_root(ptr %slot) {
      %value = load i32, ptr %slot
      %c1 = add i32 %value, 1
      %c2 = mul i32 %c1, 3
      %c3 = sub i32 %c2, 7
      %c4 = xor i32 %c3, 11
      %c5 = add i32 %c4, 13
      %c6 = mul i32 %c5, 17
      ret i32 %c6
    }

    define i32 @zzz_root(ptr %slot) {
      %value = load i32, ptr %slot
      %c1 = add i32 %value, 2
      %c2 = mul i32 %c1, 5
      %c3 = sub i32 %c2, 9
      %c4 = xor i32 %c3, 13
      %c5 = add i32 %c4, 15
      %c6 = mul i32 %c5, 19
      %outer_ptr = load ptr, ptr @outer_chain
      %member_ptr = load ptr, ptr %outer_ptr
      %leaf_ptr = load ptr, ptr %member_ptr
      %leaf_val = load i32, ptr %leaf_ptr
      %sum = add i32 %c6, %leaf_val
      ret i32 %sum
    }
    LLVM
end

private ALIAS_AND_IFUNC_IR = <<-LLVM
  @fn_target_val = global i32 10

  define i32 @aaa_root(ptr %slot) {
    %value = load i32, ptr %slot
    %c1 = add i32 %value, 1
    %c2 = mul i32 %c1, 3
    %c3 = sub i32 %c2, 7
    %c4 = xor i32 %c3, 11
    %c5 = add i32 %c4, 13
    %c6 = mul i32 %c5, 17
    ret i32 %c6
  }

  define i32 @fn_target(ptr %slot) {
    %v = load i32, ptr %slot
    %t = load i32, ptr @fn_target_val
    %sum = add i32 %v, %t
    ret i32 %sum
  }

  define ptr @fn_resolver() {
    ret ptr @fn_target
  }

  @fn_alias = alias i32 (ptr), ptr @fn_target
  @fn_ifunc = ifunc i32 (ptr), ptr @fn_resolver

  define i32 @zzz_root(ptr %slot) {
    %value = load i32, ptr %slot
    %c1 = add i32 %value, 2
    %c2 = mul i32 %c1, 5
    %c3 = sub i32 %c2, 9
    %c4 = xor i32 %c3, 13
    %c5 = add i32 %c4, 15
    %c6 = mul i32 %c5, 19
    %a = call i32 @fn_alias(ptr %slot)
    %b = call i32 @fn_ifunc(ptr %slot)
    %s1 = add i32 %c6, %a
    %s2 = add i32 %s1, %b
    ret i32 %s2
  }
  LLVM

private NAMED_STRUCT_IR = <<-LLVM
  %struct.SharedBox = type { i32, i32 }

  define i32 @aaa_root(ptr %box) {
    %f0 = getelementptr inbounds %struct.SharedBox, ptr %box, i32 0, i32 0
    %v0 = load i32, ptr %f0
    %c1 = add i32 %v0, 1
    %c2 = mul i32 %c1, 3
    %c3 = sub i32 %c2, 7
    %c4 = xor i32 %c3, 11
    %c5 = add i32 %c4, 13
    %c6 = mul i32 %c5, 17
    ret i32 %c6
  }

  define i32 @zzz_root(ptr %box) {
    %f1 = getelementptr inbounds %struct.SharedBox, ptr %box, i32 0, i32 1
    %v1 = load i32, ptr %f1
    %c1 = add i32 %v1, 2
    %c2 = mul i32 %c1, 5
    %c3 = sub i32 %c2, 9
    %c4 = xor i32 %c3, 13
    %c5 = add i32 %c4, 15
    %c6 = mul i32 %c5, 19
    ret i32 %c6
  }
  LLVM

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

    {% unless LibLLVM::IS_LT_170 %}
      it "copies constant tables up to 32 distinct global references, skips larger tables, keeps their sole-parent children with them, and balances shared globals off part 0" do
      # Exact edge (32 distinct global references): copied as available_externally.
      edge_context = LLVM::Context.new
      edge_mod = parse_ir_module(edge_context, constant_table_ir(32))
      edge_plan = edge_mod.plan_partitions(2, cluster_share: 1.0, import_instruction_limit: 64, import_depth: 4,
        local_import_instruction_limit: 64, wider_import_instruction_limit: 320, import_limit_decay: 0.7)
      fail "the 32-entry module was not split" unless edge_plan
      begin
        first_part = load_part_ir(edge_plan, 0)
        second_part = load_part_ir(edge_plan, 1)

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
        first_part = load_part_ir(large_plan, 0)
        second_part = load_part_ir(large_plan, 1)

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

      it "places a large constant table (>32 refs) used exclusively by part 0 into the last partition along with its sole-parent entries" do
        context = LLVM::Context.new
        mod = parse_ir_module(context, part0_only_large_table_ir(33))
        plan = mod.plan_partitions(2, cluster_share: 1.0, import_instruction_limit: 64, import_depth: 4,
          local_import_instruction_limit: 64, wider_import_instruction_limit: 320, import_limit_decay: 0.7)
        fail "the part-0-only 33-entry module was not split" unless plan
        begin
          first_part = load_part_ir(plan, 0)
          second_part = load_part_ir(plan, 1)

          first_part.should contain("define i32 @aaa_root(")
          first_part.should contain("external hidden constant [33 x ptr]")
          first_part.should_not contain("available_externally hidden constant [33 x ptr]")
          first_part.should_not contain("@entry_0")

          second_part.should contain("define i32 @zzz_root(")
          second_part.should contain("hidden constant [33 x ptr]")
          second_part.should contain("@entry_0 = private constant i32 0")
          second_part.should contain("@entry_32 = private constant i32 32")
        ensure
          plan.dispose
        end
      end

      describe "conservative eligibility predicate (excluded linkage kinds and COMDAT stay in part 0)" do
        {
          {"linkonce", "@target = linkonce global i32 11\n@holder = global ptr @target", "@target = linkonce global i32 11"},
          {"linkonce_odr", "@target = linkonce_odr global i32 12\n@holder = global ptr @target", "@target = linkonce_odr global i32 12"},
          {"weak", "@target = weak global i32 13\n@holder = global ptr @target", "@target = weak global i32 13"},
          {"weak_odr", "@target = weak_odr global i32 14\n@holder = global ptr @target", "@target = weak_odr global i32 14"},
          {"common", "@target = common global i32 0\n@holder = global ptr @target", "@target = common global i32 0"},
          {"comdat", "$group = comdat any\n@target = global i32 16, comdat($group)\n@holder = global ptr @target", "@target = global i32 16, comdat($group)"},
        }.each do |kind, global_defs, expected_part0_target|
          it "keeps #{kind} globals and initializers referencing them in part 0 while moving plain globals to part 1" do
            ir = excluded_linkage_ir(
              global_defs,
              "%holder_ptr = load ptr, ptr @holder\n  %loaded = load i32, ptr %holder_ptr"
            )
            context = LLVM::Context.new
            mod = parse_ir_module(context, ir)
            plan = mod.plan_partitions(2, cluster_share: 1.0, import_instruction_limit: 64, import_depth: 4,
              local_import_instruction_limit: 64, wider_import_instruction_limit: 320, import_limit_decay: 0.7)
            fail "the #{kind} module was not split" unless plan
            begin
              first_part = load_part_ir(plan, 0)
              second_part = load_part_ir(plan, 1)

              first_part.should contain(expected_part0_target)
              first_part.should contain("@holder = global ptr @target")
              first_part.should_not contain("@plain_movable")

              second_part.should contain("@plain_movable = internal global i32 5")
              second_part.should contain("@holder = external global ptr")
              second_part.should_not contain("@holder = global")
              second_part.should_not contain("@target")
            ensure
              plan.dispose
            end
          end
        end

        it "keeps appending globals in part 0" do
          ir = excluded_linkage_ir(
            "@pinned_used = private global i32 1\n@llvm.used = appending global [1 x ptr] [ptr @pinned_used], section \"llvm.metadata\"",
            "%loaded = load i32, ptr @plain_movable"
          )
          context = LLVM::Context.new
          mod = parse_ir_module(context, ir)
          plan = mod.plan_partitions(2, cluster_share: 1.0, import_instruction_limit: 64, import_depth: 4,
            local_import_instruction_limit: 64, wider_import_instruction_limit: 320, import_limit_decay: 0.7)
          fail "the appending module was not split" unless plan
          begin
            first_part = load_part_ir(plan, 0)
            second_part = load_part_ir(plan, 1)

            first_part.should contain("@llvm.used = appending global")
            second_part.should contain("@plain_movable = internal global i32 5")
            second_part.should_not contain("@llvm.used")
          ensure
            plan.dispose
          end
        end

        it "keeps available_externally globals in part 0" do
          ir = excluded_linkage_ir(
            "@target = available_externally global i32 15",
            "%loaded = load i32, ptr @target"
          )
          context = LLVM::Context.new
          mod = parse_ir_module(context, ir)
          plan = mod.plan_partitions(2, cluster_share: 1.0, import_instruction_limit: 64, import_depth: 4,
            local_import_instruction_limit: 64, wider_import_instruction_limit: 320, import_limit_decay: 0.7)
          fail "the available_externally module was not split" unless plan
          begin
            first_part = load_part_ir(plan, 0)
            second_part = load_part_ir(plan, 1)

            first_part.should contain("@target = available_externally global i32 15")
            second_part.should contain("@plain_movable = internal global i32 5")
            second_part.should contain("@target = external global i32")
            second_part.should_not contain("@target = available_externally")
          ensure
            plan.dispose
          end
        end

        it "keeps initializers referencing extern_weak declarations in part 0" do
          ir = excluded_linkage_ir(
            "@ext_weak_sym = extern_weak global i32\n@holder = global ptr @ext_weak_sym",
            "%holder_ptr = load ptr, ptr @holder\n  %loaded = ptrtoint ptr %holder_ptr to i32"
          )
          context = LLVM::Context.new
          mod = parse_ir_module(context, ir)
          plan = mod.plan_partitions(2, cluster_share: 1.0, import_instruction_limit: 64, import_depth: 4,
            local_import_instruction_limit: 64, wider_import_instruction_limit: 320, import_limit_decay: 0.7)
          fail "the extern_weak module was not split" unless plan
          begin
            first_part = load_part_ir(plan, 0)
            second_part = load_part_ir(plan, 1)

            first_part.should contain("@ext_weak_sym = extern_weak global i32")
            first_part.should contain("@holder = global ptr @ext_weak_sym")
            second_part.should contain("@plain_movable = internal global i32 5")
            second_part.should contain("@holder = external global ptr")
            second_part.should_not contain("@holder = global")
            second_part.should_not contain("@ext_weak_sym")
          ensure
            plan.dispose
          end
        end

        it "keeps unnamed globals and initializers referencing them in part 0" do
          ir = excluded_linkage_ir(
            "@0 = private global i32 17\n@holder = global ptr @0",
            "%holder_ptr = load ptr, ptr @holder\n  %loaded = load i32, ptr %holder_ptr"
          )
          context = LLVM::Context.new
          mod = parse_ir_module(context, ir)
          plan = mod.plan_partitions(2, cluster_share: 1.0, import_instruction_limit: 64, import_depth: 4,
            local_import_instruction_limit: 64, wider_import_instruction_limit: 320, import_limit_decay: 0.7)
          fail "the unnamed-global module was not split" unless plan
          begin
            first_part = load_part_ir(plan, 0)
            second_part = load_part_ir(plan, 1)

            first_part.should contain("@holder = global ptr")
            second_part.should contain("@plain_movable = internal global i32 5")
            second_part.should contain("@holder = external global ptr")
            second_part.should_not contain("@holder = global")
          ensure
            plan.dispose
          end
        end

        it "keeps constant initializers touching a linkonce_odr or weak function in part 0 without available_externally import" do
          ir = excluded_linkage_ir(
            "define linkonce_odr i32 @fn_linkonce() {\n  ret i32 9\n}\n@holder = constant ptr @fn_linkonce",
            "%fn_ptr = load ptr, ptr @holder\n  %loaded = call i32 %fn_ptr()"
          )
          context = LLVM::Context.new
          mod = parse_ir_module(context, ir)
          plan = mod.plan_partitions(2, cluster_share: 1.0, import_instruction_limit: 64, import_depth: 4,
            local_import_instruction_limit: 64, wider_import_instruction_limit: 320, import_limit_decay: 0.7)
          fail "the linkonce-function initializer module was not split" unless plan
          begin
            first_part = load_part_ir(plan, 0)
            second_part = load_part_ir(plan, 1)

            first_part.should contain("@holder = constant ptr @fn_linkonce")
            second_part.should contain("@plain_movable = internal global i32 5")
            second_part.should contain("@holder = external constant ptr")
            second_part.should_not contain("available_externally")
          ensure
            plan.dispose
          end
        end

        it "keeps a directly referenced linkonce_odr global with no initializer referrer in part 0 (baseline placement)" do
          ir = excluded_linkage_ir(
            "@counter = linkonce_odr global i32 42",
            "%loaded = load i32, ptr @counter"
          )
          context = LLVM::Context.new
          mod = parse_ir_module(context, ir)
          plan = mod.plan_partitions(2, cluster_share: 1.0, import_instruction_limit: 64, import_depth: 4,
            local_import_instruction_limit: 64, wider_import_instruction_limit: 320, import_limit_decay: 0.7)
          fail "the direct linkonce_odr module was not split" unless plan
          begin
            first_part = load_part_ir(plan, 0)
            second_part = load_part_ir(plan, 1)

            first_part.should contain("define i32 @aaa_root(")
            first_part.should contain("@counter = linkonce_odr global i32 42")
            first_part.should_not contain("@plain_movable")

            second_part.should contain("define i32 @zzz_root(")
            second_part.should contain("@plain_movable = internal global i32 5")
            second_part.should contain("@counter = external global i32")
            second_part.should_not contain("@counter = linkonce_odr")
          ensure
            plan.dispose
          end
        end

        it "keeps an initializer referencing conflicting discardable functions across partitions in part 0 (baseline placement)" do
          ir = <<-LLVM
            @plain_movable = internal global i32 5
            @fn_table = global [2 x ptr] [ptr @mmm_linkonce, ptr @zzz_linkonce]

            define i32 @aaa_root(ptr %slot) {
            entry:
              %a = load i32, ptr %slot
              %b = add i32 %a, 1
              %c = mul i32 %b, 3
              %d = sub i32 %c, 7
              %e = xor i32 %d, 11
              %f = add i32 %e, 13
              %g = mul i32 %f, 17
              %h = add i32 %g, 19
              store i32 %h, ptr %slot
              ret i32 %h
            }

            define linkonce_odr i32 @mmm_linkonce(ptr %slot) {
            entry:
              %a = load i32, ptr %slot
              %b = add i32 %a, 2
              %c = mul i32 %b, 5
              %d = sub i32 %c, 9
              %e = xor i32 %d, 13
              %f = add i32 %e, 15
              %g = mul i32 %f, 19
              %h = add i32 %g, 23
              store i32 %h, ptr %slot
              ret i32 %h
            }

            define linkonce_odr i32 @zzz_linkonce(ptr %slot) {
            entry:
              %a = load i32, ptr %slot
              %b = add i32 %a, 4
              %c = mul i32 %b, 7
              store i32 %c, ptr %slot
              ret i32 %c
            }

            define i32 @zzz_root(ptr %slot) {
            entry:
              %plain = load i32, ptr @plain_movable
              %entry_ptr = load ptr, ptr @fn_table
              %res = call i32 %entry_ptr(ptr %slot)
              %sum = add i32 %plain, %res
              ret i32 %sum
            }
            LLVM
          context = LLVM::Context.new
          mod = parse_ir_module(context, ir)
          plan = mod.plan_partitions(3, cluster_share: 1.0, import_instruction_limit: 64, import_depth: 4,
            local_import_instruction_limit: 64, wider_import_instruction_limit: 320, import_limit_decay: 0.7)
          fail "the conflicting discardable anchors module was not split" unless plan
          begin
            part0 = load_part_ir(plan, 0)
            part1 = load_part_ir(plan, 1)
            part2 = load_part_ir(plan, 2)

            part0.should contain("define i32 @aaa_root(")
            part0.should contain("@fn_table = global [2 x ptr] [ptr @mmm_linkonce, ptr @zzz_linkonce]")
            part0.should_not contain("@plain_movable")

            part1.should contain("define linkonce_odr i32 @mmm_linkonce(")
            part1.should_not contain("@fn_table = global")
            part1.should_not contain("@plain_movable")

            part2.should contain("define linkonce_odr i32 @zzz_linkonce(")
            part2.should contain("define i32 @zzz_root(")
            part2.should contain("@plain_movable = internal global i32 5")
            part2.should contain("@fn_table = external global [2 x ptr]")
            part2.should_not contain("@fn_table = global")
          ensure
            plan.dispose
          end
        end
      end

    it "distributes shared globals across non-zero partitions by deterministic name hash, keeps placement stable across unrelated edits, and resolves reverse-ordered sole-parent chains" do
      # Across 3 partitions (parts 0, 1, 2), FNV-1a places `@shared_gamma` in
      # part 1 and `@shared_alpha` in part 2 (neither in part 0). Adding an
      # unrelated shared global ahead of them leaves both home parts unchanged.
      [false, true].each do |include_extra_global|
        context = LLVM::Context.new
        mod = parse_ir_module(context, three_part_shared_globals_ir(include_extra_global: include_extra_global))
        plan = mod.plan_partitions(3, cluster_share: 1.0, import_instruction_limit: 64, import_depth: 4,
          local_import_instruction_limit: 64, wider_import_instruction_limit: 320, import_limit_decay: 0.7)
        fail "the 3-part module was not split" unless plan
        begin
          list_of_part_texts = Array.new(3) { |index| load_part_ir(plan, index) }
          part0, part1, part2 = list_of_part_texts

          part0.should contain("define i32 @aaa_root(")
          part1.should contain("define i32 @mmm_root(")
          part2.should contain("define i32 @zzz_root(")

          part0.should contain("@shared_gamma = external global i32")
          part0.should contain("@shared_alpha = external global i32")

          part1.should contain("@shared_gamma = global i32 11")
          part1.should contain("@shared_alpha = external global i32")

          part2.should contain("@shared_gamma = external global i32")
          part2.should contain("@shared_alpha = global i32 22")

          # Reverse-ordered sole-parent chain `@chain_leaf -> @chain_mid -> @chain_root`
          # resolves to `@chain_root`'s home (part 2) without leaking into parts 0 or 1.
          part0.should_not contain("@chain_leaf")
          part0.should_not contain("@chain_mid")
          part0.should_not contain("@chain_root")
          part1.should_not contain("@chain_leaf")
          part1.should_not contain("@chain_mid")
          part1.should_not contain("@chain_root")
          part2.should contain("@chain_leaf = private global i32 7")
          part2.should contain("@chain_mid = private global ptr @chain_leaf")
          part2.should contain("@chain_root = private global ptr @chain_mid")
        ensure
          plan.dispose
        end
      end
    end

    it "keeps initializers referencing a discardable COMDAT global with it in part 0 so both partitions optimize, link, and execute cleanly" do
      LLVM.init_native_target
      triple = LLVM.default_target_triple
      target_machine = LLVM::Target.from_triple(triple).create_target_machine(triple)

      begin
        # 1. IR-level + post-O3 check with explicit COMDAT and NO independently live peer.
        comdat_context = LLVM::Context.new
        comdat_mod = parse_ir_module(comdat_context, discardable_comdat_chain_ir(with_comdat: true))
        comdat_plan = comdat_mod.plan_partitions(2, cluster_share: 1.0, import_instruction_limit: 64, import_depth: 4,
          local_import_instruction_limit: 64, wider_import_instruction_limit: 320, import_limit_decay: 0.7)
        fail "the COMDAT chain module was not split" unless comdat_plan
        begin
          part0_ctx, part0_mod, _ = comdat_plan.load_part(0)
          part1_ctx, part1_mod, _ = comdat_plan.load_part(1)
          begin
            part0_before = part0_mod.to_s
            part1_before = part1_mod.to_s

            part0_before.should contain("define i32 @aaa_root(")
            part0_before.should contain("@leaf = private global i32 42")
            part0_before.should contain("@member = linkonce_odr global ptr @leaf, comdat($group)")
            part0_before.should contain("@outer = global ptr @member")
            part0_before.should contain("@outer_chain = global ptr @outer")

            part1_before.should contain("define i32 @zzz_root(")
            part1_before.should contain("@outer_chain = external global ptr")
            part1_before.should_not contain("@member")
            part1_before.should_not contain("@leaf")
            part1_before.should_not contain("@outer = global")

            LLVM::PassBuilderOptions.new do |options|
              LLVM.run_passes(part0_mod, "default<O3>", target_machine, options).null?.should be_true
              LLVM.run_passes(part1_mod, "default<O3>", target_machine, options).null?.should be_true
            end

            part0_after = part0_mod.to_s
            part0_after.should contain("@outer_chain =")
            part0_after.should contain("@member = linkonce_odr")
          ensure
            part0_ctx.dispose
            part1_ctx.dispose
          end
        ensure
          comdat_plan.dispose
        end

        # 2. End-to-end optimize (`default<O3>`), emit `.o`, link, and execute
        #    with no independently live peer (uses ELF COMDAT on non-Darwin, and
        #    discardable `linkonce_odr` on Darwin where Mach-O lacks COMDAT).
        link_with_comdat = {% if flag?(:darwin) %} false {% else %} true {% end %}
        link_context = LLVM::Context.new
        link_mod = parse_ir_module(link_context, discardable_comdat_chain_ir(with_comdat: link_with_comdat))
        link_plan = link_mod.plan_partitions(2, cluster_share: 1.0, import_instruction_limit: 64, import_depth: 4,
          local_import_instruction_limit: 64, wider_import_instruction_limit: 320, import_limit_decay: 0.7)
        fail "the linkable discardable-global module was not split" unless link_plan

        work_dir = File.tempname("llvm_partition_comdat_link")
        Dir.mkdir_p(work_dir)
        begin
          object_paths = Array(String).new(2)
          2.times do |index|
            part_ctx, part_mod, _ = link_plan.load_part(index)
            begin
              part_mod.target = triple
              part_mod.data_layout = target_machine.data_layout
              LLVM::PassBuilderOptions.new do |options|
                LLVM.run_passes(part_mod, "default<O3>", target_machine, options).null?.should be_true
              end
              object_path = File.join(work_dir, "part#{index}.o")
              target_machine.emit_obj_to_file(part_mod, object_path)
              object_paths << object_path
            ensure
              part_ctx.dispose
            end
          end

          # With slot = 0:
          #   aaa_root: ((((((0+1)*3)-7)^11)+13)*17) = 68
          #   zzz_root: ((((((0+2)*5)-9)^13)+15)*19) + 42 = 513 + 42 = 555
          driver_path = File.join(work_dir, "driver.c")
          exe_path = File.join(work_dir, "driver")
          File.write(driver_path, <<-C)
            extern int aaa_root(int *slot);
            extern int zzz_root(int *slot);
            int main(void) {
              int slot = 0;
              int a = aaa_root(&slot);
              int z = zzz_root(&slot);
              return (a == 68 && z == 555) ? 0 : 1;
            }
            C

          cc = ENV["CC"]? || "cc"
          link_stderr = IO::Memory.new
          link_status = Process.run(cc, [driver_path, object_paths[0], object_paths[1], "-o", exe_path], error: link_stderr)
          link_status.success?.should be_true, "link failed: #{link_stderr}"

          run_status = Process.run(exe_path)
          run_status.success?.should be_true
        ensure
          link_plan.dispose
          FileUtils.rm_rf(work_dir)
        end
      ensure
        target_machine.dispose
      end
    end

    it "materializes non-zero partitions referencing function aliases and ifuncs via both #part_bitcode and #load_part without out-of-bounds role reads" do
      context = LLVM::Context.new
      mod = parse_ir_module(context, ALIAS_AND_IFUNC_IR)
      plan = mod.plan_partitions(2, cluster_share: 1.0, import_instruction_limit: 64, import_depth: 4,
        local_import_instruction_limit: 64, wider_import_instruction_limit: 320, import_limit_decay: 0.7)
      fail "the alias/ifunc module was not split" unless plan
      begin
        part0_ir = load_part_ir(plan, 0)
        part0_ir.should contain("define i32 @aaa_root(")
        part0_ir.should contain("define i32 @fn_target(")
        part0_ir.should contain("define ptr @fn_resolver(")
        part0_ir.should contain("@fn_alias = alias i32 (ptr), ptr @fn_target")
        part0_ir.should contain("@fn_ifunc = ifunc i32 (ptr), ptr @fn_resolver")

        direct_ctx, direct_mod, direct_hash = plan.load_part(1)
        parsed_ctx = LLVM::Context.new
        bitcode = plan.part_bitcode(1)
        begin
          expected_hash = LLVM::Blake3.hexdigest(bitcode.to_slice)
          parsed_mod = LLVM::Module.parse(bitcode, parsed_ctx)
          part1_ir = direct_mod.to_s

          direct_hash.should eq(expected_hash)
          part1_ir.should eq(parsed_mod.to_s)
          part1_ir.should contain("define i32 @zzz_root(")
          part1_ir.should contain("declare i32 @fn_alias(ptr)")
          part1_ir.should contain("declare i32 @fn_ifunc(ptr)")
          part1_ir.should_not contain("@fn_alias = alias")
          part1_ir.should_not contain("@fn_ifunc = ifunc")
        ensure
          bitcode.dispose
          direct_ctx.dispose
          parsed_ctx.dispose
        end
      ensure
        plan.dispose
      end
    end

    it "isolates identified struct names in a fresh context inside #load_part so digests match #part_bitcode even when another context defines a conflicting struct" do
      context = LLVM::Context.new
      mod = parse_ir_module(context, NAMED_STRUCT_IR)
      plan = mod.plan_partitions(2, cluster_share: 1.0, import_instruction_limit: 64, import_depth: 4,
        local_import_instruction_limit: 64, wider_import_instruction_limit: 320, import_limit_decay: 0.7)
      fail "the named-struct module was not split" unless plan
      populated_ctx = LLVM::Context.new
      begin
        populated_ctx.struct([populated_ctx.int64], "struct.SharedBox")

        2.times do |index|
          direct_ctx, direct_mod, direct_hash = plan.load_part(index)
          parsed_ctx = LLVM::Context.new
          bitcode = plan.part_bitcode(index)
          begin
            expected_hash = LLVM::Blake3.hexdigest(bitcode.to_slice)
            parsed_mod = LLVM::Module.parse(bitcode, parsed_ctx)
            collided_mod = LLVM::Module.parse(bitcode, populated_ctx)

            # Confirm the populated context actually renames the identified struct.
            collided_mod.to_s.should contain("%struct.SharedBox.#{index}")
            collided_mod.to_s.should_not eq(parsed_mod.to_s)

            # `#load_part` uses a fresh context, preserving canonical type names and hash.
            direct_hash.should eq(expected_hash)
            direct_mod.to_s.should eq(parsed_mod.to_s)
            direct_mod.to_s.should contain("%struct.SharedBox = type { i32, i32 }")
            direct_mod.to_s.should_not contain("%struct.SharedBox.0")
          ensure
            bitcode.dispose
            direct_ctx.dispose
            parsed_ctx.dispose
          end
        end
      ensure
        populated_ctx.dispose
        plan.dispose
      end
    end

    it "materializes each partition directly via #load_part with the exact IR and BLAKE3 hash of #part_bitcode, and rejects invalid indices or disposed plans" do
      context = LLVM::Context.new
      mod = parse_ir_module(context, PARTITIONED_IR)
      plan = mod.plan_partitions(2, cluster_share: 1.0, import_instruction_limit: 64, import_depth: 4,
        local_import_instruction_limit: 64, wider_import_instruction_limit: 320, import_limit_decay: 0.7)
      fail "the module was not split" unless plan
      begin
        # Accepted at smallest valid index (0) and largest valid index (1).
        2.times do |index|
          direct_ctx, direct_mod, direct_hash = plan.load_part(index)
          parsed_ctx = LLVM::Context.new
          unhashed_ctx, unhashed_mod, unhashed_digest = plan.load_part(index, hashes: false)
          bitcode = plan.part_bitcode(index)
          begin
            expected_hash = LLVM::Blake3.hexdigest(bitcode.to_slice)
            parsed_mod = LLVM::Module.parse(bitcode, parsed_ctx)

            direct_hash.should eq(expected_hash)
            direct_mod.to_s.should eq(parsed_mod.to_s)

            unhashed_digest.should be_nil
            unhashed_mod.to_s.should eq(parsed_mod.to_s)
          ensure
            bitcode.dispose
            direct_ctx.dispose
            parsed_ctx.dispose
            unhashed_ctx.dispose
          end
        end

        expect_raises(ArgumentError, "release partition index cannot be negative: -1") { plan.part_bitcode(-1) }
        expect_raises(Exception, "BUG: failed to read release partition 2: no such release partition") { plan.part_bitcode(2) }
        expect_raises(ArgumentError, "release partition index cannot be negative: -1") { plan.load_part(-1) }
        expect_raises(Exception, "BUG: failed to read release partition 2: no such release partition") { plan.load_part(2) }
      ensure
        plan.dispose
      end

      expect_raises(Exception, "BUG: release partition plan was disposed") { plan.part_bitcode(0) }
      expect_raises(Exception, "BUG: release partition plan was disposed") { plan.load_part(0) }
    end
    {% else %}
      it "returns nil on LLVM versions earlier than 17 without modifying the module" do
        context = LLVM::Context.new
        mod = parse_ir_module(context, PARTITIONED_IR)
        before = mod.to_s
        plan = mod.plan_partitions(2, cluster_share: 1.0, import_instruction_limit: 64, import_depth: 4,
          local_import_instruction_limit: 64, wider_import_instruction_limit: 320, import_limit_decay: 0.7)
        plan.should be_nil
        mod.to_s.should eq(before)
      end
    {% end %}
  end
end
