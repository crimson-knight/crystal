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

private def first_part_ir(plan : LLVM::PartitionPlan) : String
  context, mod, _ = plan.load_part(0_u32)
  mod.to_s
ensure
  context.try(&.dispose)
end

# Exercise a resolver on both sides of the alphabetical partition cut.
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

  define ptr @aa_resolver() {
    ret ptr @fn_target
  }

  @fn_alias = alias i32 (ptr), ptr @fn_target
  @fn_ifunc = ifunc i32 (ptr), ptr @aa_resolver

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

# The alias is a promotion witness. The last root calls it from part one,
# while the resolver in part zero takes the address of a remote implementation.
private INDIRECT_IR = <<-LLVM
  @payload = internal global i32 41
  @data_alias = hidden alias i32, ptr @payload
  @local_call = internal alias i32 (i32), ptr @base
  @dispatch = hidden ifunc i32 (i32), ptr @resolver
  @forward = alias i32 (i32), ptr @dispatch

  define i32 @base(i32 %x) { ret i32 %x }
  define ptr @resolver() { ret ptr @zzzz_impl }
  define internal i32 @zzzz_impl(i32 %x) { ret i32 %x }
  define i32 @zzz_root() {
    %x = load i32, ptr @data_alias
    %a = call i32 @local_call(i32 %x)
    %b = call i32 @dispatch(i32 %a)
    %c = call i32 @forward(i32 %b)
    ret i32 %c
  }
  LLVM

{% unless LibLLVM::IS_LT_170 %}
  # Pinning b_resolver alone moves the two-instruction caller across the
  # cut. Independent O3 passes can then discard the only dispatch definition.
  private RESOLVED_CALL = <<-LLVM
    @flag = internal global i1 true
    @dispatch = linkonce ifunc i32 (), ptr @b_resolver
    define i32 @a_caller() {
      %answer = call i32 @dispatch()
      ret i32 %answer
    }
    define ptr @b_resolver() {
      %flag = load volatile i1, ptr @flag
      %impl = select i1 %flag, ptr @z0, ptr @z1
      ret ptr %impl
    }
    define i32 @z0() { ret i32 42 }
    define i32 @z1() { ret i32 17 }
    LLVM

  private def run_indirect_objects(machine : LLVM::TargetMachine, home : LLVM::Module, other : LLVM::Module) : Nil
    driver = File.tempfile("dispatch", ".c", &.print("extern int a_caller(void); int main(void) { return a_caller(); }"))
    first = "#{driver.path}.0.o"
    last = "#{driver.path}.1.o"
    executable = "#{driver.path}.exe"
    machine.emit_obj_to_file(home, first)
    machine.emit_obj_to_file(other, last)
    Process.run("cc", [driver.path, first, last, "-o", executable], error: Process::Redirect::Inherit).success?.should be_true
    Process.run(executable).exit_code.should eq(42)
  ensure
    File.delete?(executable) if executable
    File.delete?(last) if last
    File.delete?(first) if first
    driver.try(&.delete)
  end

  private def optimize_and_link_indirect(source : String) : {String, String}
    LLVM.init_native_target
    triple = LLVM.default_target_triple
    machine = LLVM::Target.from_triple(triple).create_target_machine(triple)
    context = LLVM::Context.new
    mod = parse_ir_module(context, source)
    mod.target = triple
    mod.data_layout = machine.data_layout
    mod.verify
    plan = indirect_plan(mod) || fail "expected two independently optimized modules"
    first_ctx, home, _ = plan.load_part(0_u32, hashes: false)
    last_ctx, other, _ = plan.load_part(1_u32, hashes: false)
    parts = {home.to_s, other.to_s}
    {home, other}.each do |part|
      part.verify
      LLVM::PassBuilderOptions.new do |options|
        LLVM.run_passes(part, "default<O3>", machine, options)
      end
      part.verify
    end
    {% if flag?(:darwin) || (flag?(:linux) && !flag?(:android) && !flag?(:musl) && (flag?(:x86_64) || flag?(:aarch64))) %}
      run_indirect_objects(machine, home, other)
    {% end %}
    transfer = other.write_bitcode_to_memory_buffer
    home.link(LLVM::Module.parse(transfer, first_ctx))
    home.verify
    home.list_of_referenced_declaration_names.should be_empty
    parts
  ensure
    transfer.try(&.dispose)
    first_ctx.try(&.dispose)
    last_ctx.try(&.dispose)
    plan.try(&.dispose)
    context.try(&.dispose)
    machine.try(&.dispose)
  end

  private def indirect_plan(mod : LLVM::Module) : LLVM::PartitionPlan?
    mod.plan_partitions(2, cluster_share: 1.0, import_instruction_limit: 64, import_depth: 4,
      local_import_instruction_limit: 64, wider_import_instruction_limit: 320, import_limit_decay: 0.7)
  end

  # LLVM's linker consumes the second module and requires a shared context.
  # Transfer the direct reader's second part only after verifying it in isolation.
  private def verified_indirect_parts(source : String) : {String, String}
    context = LLVM::Context.new
    mod = parse_ir_module(context, source)
    mod.verify
    plan = indirect_plan(mod) || fail "expected a split for valid indirect symbols"
    first_ctx, first, first_hash = plan.load_part(0_u32)
    last_ctx, last, last_hash = plan.load_part(1_u32)
    first.verify
    last.verify
    first_buffer = plan.part_bitcode(0)
    last_buffer = plan.part_bitcode(1)
    first_hash.should eq(LLVM::Blake3.hexdigest(first_buffer.to_slice))
    last_hash.should eq(LLVM::Blake3.hexdigest(last_buffer.to_slice))
    parsed_ctx = LLVM::Context.new
    parsed_first = LLVM::Module.parse(first_buffer, parsed_ctx)
    parsed_last = LLVM::Module.parse(last_buffer, parsed_ctx)
    parsed_first.verify
    parsed_last.verify
    home = first.to_s
    caller = last.to_s
    home.should eq(parsed_first.to_s)
    caller.should eq(parsed_last.to_s)

    transfer = last.write_bitcode_to_memory_buffer
    first.link(LLVM::Module.parse(transfer, first_ctx))
    parsed_first.link(parsed_last)
    first.verify
    parsed_first.verify
    first.list_of_referenced_declaration_names.should be_empty
    parsed_first.list_of_referenced_declaration_names.should be_empty
    first.to_s.should eq(parsed_first.to_s)
    first.to_s.should contain("define i32 @zzz_root(")
    {home, caller}
  ensure
    transfer.try(&.dispose)
    first_buffer.try(&.dispose)
    last_buffer.try(&.dispose)
    first_ctx.try(&.dispose)
    last_ctx.try(&.dispose)
    parsed_ctx.try(&.dispose)
    plan.try(&.dispose)
    context.try(&.dispose)
  end

  private def assert_indirect_refusal(valid : String, invalid : String, diagnostic : String, source : String = INDIRECT_IR) : Nil
    home, caller = verified_indirect_parts(source)
    home.should contain("@__crystal_local.local_call = hidden ")
    caller.should contain("declare hidden i32 @__crystal_local.local_call(i32)")
    context = LLVM::Context.new
    mod = parse_ir_module(context, source.sub(valid, invalid))
    before = mod.to_s
    before.should contain("@local_call = internal ")
    expect_raises(Exception, diagnostic) { mod.verify }
    indirect_plan(mod).should be_nil
    mod.to_s.should eq(before)
  ensure
    context.try(&.dispose)
  end
{% end %}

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
    {% unless LibLLVM::IS_LT_170 %}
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

      it "keeps early and late resolvers with their ifunc and links both readers" do
        {"aa_resolver", "zzzz_resolver"}.each do |resolver|
          home, caller = verified_indirect_parts(ALIAS_AND_IFUNC_IR.gsub("aa_resolver", resolver))
          home.should contain("define i32 @aaa_root(")
          home.should contain("define i32 @fn_target(")
          home.should contain("define ptr @#{resolver}(")
          home.should contain("@fn_alias = alias i32 (ptr), ptr @fn_target")
          home.should contain("@fn_ifunc = ifunc i32 (ptr), ptr @#{resolver}")
          caller.should contain("define i32 @zzz_root(")
          caller.should contain("declare i32 @fn_alias(ptr)")
          caller.should contain("declare i32 @fn_ifunc(ptr)")
          caller.should_not contain("@fn_alias = alias")
          caller.should_not contain("@fn_ifunc = ifunc")
          caller.should_not contain("@#{resolver}(")
        end
      end

      it "keeps a chain of resolver aliases with the function definition" do
        source = INDIRECT_IR.sub("ptr @resolver", "ptr @second\n@second = alias ptr (), ptr @first\n@first = alias ptr (), ptr @resolver")
        home, caller = verified_indirect_parts(source)
        home.should contain("@dispatch = hidden ifunc i32 (i32), ptr @second")
        home.should contain("@second = alias ptr (), ptr @first")
        home.should contain("@first = alias ptr (), ptr @resolver")
        home.should contain("define ptr @resolver()")
        caller.should_not contain("@resolver")
      end

      it "keeps callable and data alias types and visibility on live declarations" do
        home, caller = verified_indirect_parts(INDIRECT_IR)
        home.should contain("@forward = alias i32 (i32), ptr @dispatch")
        home.should contain("@data_alias = hidden alias i32, ptr @payload")
        caller.should contain("@data_alias = external hidden global i32")
        caller.should contain("declare hidden i32 @__crystal_local.local_call(i32)")
        caller.should contain("declare hidden i32 @dispatch(i32)")
        caller.should contain("declare i32 @forward(i32)")
      end

      it "links a remote implementation while keeping the resolver's comdat in the owner" do
        source = INDIRECT_IR.sub("define ptr @resolver()", "$group = comdat any\ndefine ptr @resolver() comdat($group)")
        home, caller = verified_indirect_parts(source)
        home.should contain("define ptr @resolver() comdat($group)")
        home.should contain("declare hidden i32 @__crystal_local.zzzz_impl(i32)")
        caller.should contain("define hidden i32 @__crystal_local.zzzz_impl(")
        caller.should_not contain("@resolver")
      end

      it "preserves explicit local binding independently of visibility" do
        source = INDIRECT_IR.gsub("hidden", "dso_local").sub("@forward = alias", "@forward = dso_local alias")
        home, caller = verified_indirect_parts(source)
        home.should contain("@dispatch = dso_local ifunc")
        home.should contain("@forward = dso_local alias")
        home.should contain("@data_alias = dso_local alias")
        caller.should contain("declare dso_local i32 @dispatch(i32)")
        caller.should contain("declare dso_local i32 @forward(i32)")
        caller.should contain("@data_alias = external dso_local global i32")
      end

      it "verifies a lone alias before promoting it for a remote caller" do
        source = <<-LLVM
          @local_call = internal alias i32 (i32), ptr @base
          define i32 @base(i32 %x) { ret i32 %x }
          define i32 @zzz_root() {
            %x = call i32 @local_call(i32 41)
            ret i32 %x
          }
          LLVM
        assert_indirect_refusal("define i32 @base(i32 %x) { ret i32 %x }", "declare i32 @base(i32)", "Alias must point to a definition", source)
      end

      it "verifies a lone ifunc before promoting it for a remote caller" do
        source = <<-LLVM
          @local_call = internal ifunc i32 (i32), ptr @resolve
          define ptr @resolve() { ret ptr @base }
          define i32 @base(i32 %x) { ret i32 %x }
          define i32 @zzz_root() {
            %x = call i32 @local_call(i32 41)
            ret i32 %x
          }
          LLVM
        assert_indirect_refusal("define ptr @resolve", "define available_externally ptr @resolve", "IFunc resolver must be a definition", source)
      end

      it "keeps the only caller of a discardable or weak ifunc with its definition through O3" do
        {"linkonce", "linkonce_odr", "weak", "weak_odr"}.each do |linkage|
          home, caller = optimize_and_link_indirect(RESOLVED_CALL.sub("linkonce", linkage))
          home.should contain("@dispatch = #{linkage} ifunc")
          home.should contain("define i32 @a_caller()")
          home.should contain("define ptr @b_resolver()")
          caller.should_not contain("@dispatch")
          caller.should contain("define i32 @z0(")
          caller.should contain("define i32 @z1(")
        end
      end

      it "keeps a discardable or weak alias with its caller through O3" do
        {"linkonce", "linkonce_odr", "weak", "weak_odr"}.each do |linkage|
          home, other = optimize_and_link_indirect(<<-LLVM)
            @dispatch = #{linkage} alias i32 (), ptr @b_target
            define i32 @a_caller() {
              %answer = call i32 @dispatch()
              ret i32 %answer
            }
            define i32 @b_target() { ret i32 42 }
            define i32 @z1() { ret i32 17 }
            LLVM
          home.should contain("@dispatch = #{linkage} alias")
          home.should contain("define i32 @a_caller()")
          other.should_not contain("@dispatch")
          other.should contain("define i32 @z1(")
        end
      end

      it "promotes a function used only by the prefix of a pinned weak alias caller" do
        # A relative address keeps the text segment free of dynamic relocations.
        home, other = optimize_and_link_indirect(<<-LLVM)
          @dispatch = weak alias i32 (), ptr @b_target
          define i32 @a_caller() prefix i64 sub (i64 ptrtoint (ptr @z_payload to i64), i64 ptrtoint (ptr @a_caller to i64)) {
            %answer = call i32 @dispatch()
            ret i32 %answer
          }
          define i32 @b_target() { ret i32 42 }
          define internal i32 @z_payload() { ret i32 17 }
          LLVM
        home.should contain("prefix i64 sub (i64 ptrtoint (ptr @__crystal_local.z_payload to i64), i64 ptrtoint (ptr @a_caller to i64))")
        home.should contain("declare hidden i32 @__crystal_local.z_payload()")
        other.should contain("define hidden i32 @__crystal_local.z_payload()")
      end

      {% if (flag?(:aarch64) || flag?(:x86_64)) && !flag?(:big_endian) %}
        it "promotes a function used only by prologue data on a pinned caller" do
          # LLVM requires a valid entry sequence that skips the metadata.
          # Jump over all 16 bytes with B +16 (arm64) or JMP +14 (x86-64).
          branch = {{ flag?(:aarch64) ? "335544324" : "3819" }}
          home, other = optimize_and_link_indirect(<<-LLVM)
            @dispatch = weak alias i32 (), ptr @b_target
            define i32 @a_caller() prologue { i32, i32, i64 } { i32 #{branch}, i32 0, i64 sub (i64 ptrtoint (ptr @z_payload to i64), i64 ptrtoint (ptr @a_caller to i64)) } {
              %answer = call i32 @dispatch()
              ret i32 %answer
            }
            define i32 @b_target() { ret i32 42 }
            define internal i32 @z_payload() { ret i32 17 }
            LLVM
          home.should contain("prologue { i32, i32, i64 } { i32 #{branch}, i32 0, i64 sub (i64 ptrtoint (ptr @__crystal_local.z_payload to i64), i64 ptrtoint (ptr @a_caller to i64)) }")
          home.should contain("declare hidden i32 @__crystal_local.z_payload()")
          other.should contain("define hidden i32 @__crystal_local.z_payload()")
        end
      {% end %}

      it "leaves an unreferenced payload local when the caller has no attached data" do
        home, other = optimize_and_link_indirect(<<-LLVM)
          @dispatch = weak alias i32 (), ptr @b_target
          define i32 @a_caller() {
            %answer = call i32 @dispatch()
            ret i32 %answer
          }
          define i32 @b_target() { ret i32 42 }
          define internal i32 @z_payload() { ret i32 17 }
          LLVM
        home.should_not contain("z_payload")
        other.should contain("define internal i32 @z_payload()")
      end

      it "refuses one part, one step below the smallest split, and leaves the module unchanged" do
        context = LLVM::Context.new
        begin
          mod = parse_ir_module(context, PARTITIONED_IR)
          before = mod.to_s
          mod.plan_partitions(1, cluster_share: 1.0, import_instruction_limit: 64, import_depth: 4,
            local_import_instruction_limit: 64, wider_import_instruction_limit: 320, import_limit_decay: 0.7).should be_nil
          mod.to_s.should eq(before)
        ensure
          context.dispose
        end
      end

      it "refuses a declarations-only module and accepts its first function definition" do
        context = LLVM::Context.new
        begin
          empty = parse_ir_module(context, "declare i32 @root()")
          before = empty.to_s
          indirect_plan(empty).should be_nil
          empty.to_s.should eq(before)
          defined = parse_ir_module(context, "define i32 @root() { ret i32 42 }")
          plan = indirect_plan(defined) || fail "expected a split with one definition"
          begin
            first_part_ir(plan).should contain("define i32 @root()")
          ensure
            plan.dispose
          end
        ensure
          context.dispose
        end
      end

      it "keeps a weak indirect address in its owner without importing its initializer" do
        source = RESOLVED_CALL.sub("define i32 @a_caller", "@slot = constant ptr @dispatch\ndefine i32 @a_caller")
        source = source.sub("%answer = call i32 @dispatch()", "%fn = load volatile ptr, ptr @slot\n  %answer = call i32 %fn()")
        home, other = optimize_and_link_indirect(source)
        home.should contain("@slot = constant ptr @dispatch")
        other.should contain("define i32 @a_caller()")
        other.should contain("@slot = external constant ptr")
        other.should_not contain("@dispatch")
      end

      it "emits both discardable implementations when only a remote resolver takes their addresses" do
        source = RESOLVED_CALL.sub("define i32 @z0", "define linkonce i32 @z0")
        source = source.sub("define i32 @z1", "define linkonce_odr i32 @z1")
        home, other = optimize_and_link_indirect(source)
        home.should contain("declare i32 @z0()")
        home.should contain("declare i32 @z1()")
        other.should contain("define weak i32 @z0(")
        other.should contain("define weak_odr i32 @z1(")
      end

      it "leaves a strong ifunc callable from the other object after independent O3" do
        home, other = optimize_and_link_indirect(RESOLVED_CALL.sub("linkonce ifunc", "ifunc"))
        home.should contain("@dispatch = ifunc")
        other.should contain("define i32 @a_caller()")
        other.should contain("declare i32 @dispatch()")
      end

      it "refuses invalid ifunc linkage before promotion" do
        assert_indirect_refusal("hidden ifunc", "available_externally ifunc", "IFunc should have")
      end

      it "refuses a data object as resolver before promotion" do
        assert_indirect_refusal("ptr @resolver", "ptr @payload", "IFunc must have a Function resolver")
      end

      it "refuses a missing resolver body before promotion" do
        assert_indirect_refusal("define ptr @resolver() { ret ptr @zzzz_impl }", "declare ptr @resolver()", "IFunc resolver must be a definition")
      end

      it "refuses an available_externally resolver body before promotion" do
        assert_indirect_refusal("define ptr @resolver", "define available_externally ptr @resolver", "IFunc resolver must be a definition")
      end

      it "refuses an integer return from a resolver before promotion" do
        assert_indirect_refusal("ptr @resolver() { ret ptr @zzzz_impl", "i32 @resolver() { ret i32 0", "IFunc resolver must return a pointer")
      end

      it "refuses a declaration as an alias target before promotion" do
        assert_indirect_refusal("define i32 @base(i32 %x) { ret i32 %x }", "declare i32 @base(i32)", "Alias must point to a definition")
      end

      it "refuses an alias cycle before promotion" do
        assert_indirect_refusal("ptr @base", "ptr @loop\n@loop = alias i32 (i32), ptr @local_call", "Aliases cannot form a cycle")
      end

      it "refuses an interposable intermediate alias before promotion" do
        assert_indirect_refusal("ptr @base", "ptr @weak\n@weak = weak alias i32 (i32), ptr @base", "Alias cannot point to an interposable alias")
      end

      it "refuses an ordinary alias to an available_externally body before promotion" do
        assert_indirect_refusal("define i32 @base", "define available_externally i32 @base", "Alias must point to a definition")
      end

      it "drops declarations used only by a discarded initializer and preserves live references" do
        context = LLVM::Context.new
        mod = parse_ir_module(context, <<-LLVM)
          @data = global i32 1
          @addresses = global [2 x i64] [i64 ptrtoint (ptr @aaa_root to i64), i64 ptrtoint (ptr @data to i64)]
          @live_data = external global i32
          declare void @live_call()
          define void @aaa_root() { ret void }
          define i32 @zzz_root() {
            call void @live_call()
            %v = load i32, ptr @live_data
            ret i32 %v
          }
          LLVM
        plan = mod.plan_partitions(2, cluster_share: 1.0, import_instruction_limit: 64, import_depth: 4,
          local_import_instruction_limit: 64, wider_import_instruction_limit: 320, import_limit_decay: 0.7)
        fail "the initializer module was not split" unless plan
        first = first_part_ir(plan)
        first.should contain("@addresses = global")
        first.should contain("ptrtoint (ptr @aaa_root to i64)")
        first.should contain("ptrtoint (ptr @data to i64)")
        direct_context, direct_mod, digest = plan.load_part(1_u32)
        bitcode = plan.part_bitcode(1)
        parsed_context = LLVM::Context.new
        second = direct_mod.to_s
        second.should eq(LLVM::Module.parse(bitcode, parsed_context).to_s)
        digest.should eq(LLVM::Blake3.hexdigest(bitcode.to_slice))
        second.should contain("define i32 @zzz_root(")
        second.should contain("declare void @live_call(")
        second.should contain("@live_data = external global")
        second.should_not contain("@addresses")
        second.should_not contain("@aaa_root")
        second.should_not contain("@data")
      ensure
        bitcode.try(&.dispose)
        direct_context.try(&.dispose)
        parsed_context.try(&.dispose)
        plan.try(&.dispose)
        context.try(&.dispose)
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

          {0_u32, 1_u32}.each do |index|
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
          context.dispose
        end
      end
    {% else %}
      it "returns nil on LLVM versions earlier than 17 without modifying the module" do
        context = LLVM::Context.new
        # LLVM 14 and earlier default to typed pointers.
        mod = parse_ir_module(context, <<-LLVM)
          define void @aaa_root() { ret void }
          define void @zzz_root() { ret void }
          LLVM
        before = mod.to_s
        plan = mod.plan_partitions(2, cluster_share: 1.0, import_instruction_limit: 64, import_depth: 4,
          local_import_instruction_limit: 64, wider_import_instruction_limit: 320, import_limit_decay: 0.7)
        plan.should be_nil
        mod.to_s.should eq(before)
      ensure
        context.try(&.dispose)
      end
    {% end %}
  end
end

private WASI_EXCEPTION_TAG = ".tagtype __cpp_exception i32\n.globl __cpp_exception\n__cpp_exception:\n"

private def plan_wasi_parts(mod : LLVM::Module) : LLVM::PartitionPlan?
  mod.plan_partitions(2, cluster_share: 1.0, import_instruction_limit: 64, import_depth: 4,
    local_import_instruction_limit: 64, wider_import_instruction_limit: 320, import_limit_decay: 0.7)
end

private def check_wasi_part(plan : LLVM::PartitionPlan, index : UInt32) : String
  direct_context, direct, digest = plan.load_part(index)
  direct.verify
  buffer = plan.part_bitcode(index)
  digest.should eq(LLVM::Blake3.hexdigest(buffer.to_slice))
  parsed_context = LLVM::Context.new
  parsed = LLVM::Module.parse(buffer, parsed_context)
  parsed.verify
  direct.to_s.should eq(parsed.to_s)
  direct.to_s
ensure
  buffer.try(&.dispose)
  parsed_context.try(&.dispose)
  direct_context.try(&.dispose)
end

describe LLVM::Module do
  describe "#plan_partitions" do
    it "preserves the original tagged module when ordinary splitting or island extraction refuses it" do
      context = LLVM::Context.new
      mod = parse_ir_module(context, PARTITIONED_IR)
      mod.target = "wasm32-unknown-wasi"
      mod.append_inline_asm(WASI_EXCEPTION_TAG)
      original = mod.to_s
      mod.split_to_bitcode(2) { |_, _| fail "unexpected bitcode" }.should be_false
      mod.to_s.should eq(original)
      mod.split_off_island_to_bitcode(["aaa_root"], 64, 4).should be_nil
      mod.to_s.should eq(original)
    ensure
      context.try(&.dispose)
    end

    context "at the boundary of two WASI release parts" do
      it "gives the WASI tag to part zero in both readers and keeps it after a failed read" do
        context = LLVM::Context.new
        mod = parse_ir_module(context, PARTITIONED_IR)
        mod.target = "wasm32-unknown-wasi"
        mod.append_inline_asm(WASI_EXCEPTION_TAG)
        mod.can_be_split?.should eq({{ !LibLLVM::IS_LT_170 }})
        original = mod.to_s
        plan = plan_wasi_parts(mod)
        {% if LibLLVM::IS_LT_170 %}
          plan.should be_nil
          mod.to_s.should eq(original)
        {% else %}
          fail "the WASI tag prevented partitioning" unless plan
          owner = check_wasi_part(plan, 0_u32)
          owner.should contain(".tagtype __cpp_exception i32")
          owner.should contain("__cpp_exception:")
          other = check_wasi_part(plan, 1_u32)
          other.should_not contain("__cpp_exception")
          message = "BUG: failed to read release partition 2: no such release partition"
          expect_raises(LLVM::PartitionPlan::Error, message) { plan.load_part(2_u32) }
          expect_raises(LLVM::PartitionPlan::Error, message) { plan.part_bitcode(2_u32) }
          check_wasi_part(plan, 0_u32).should eq(owner)
          check_wasi_part(plan, 1_u32).should eq(other)
        {% end %}
      ensure
        plan.try(&.dispose)
        context.try(&.dispose)
      end
    end

    context "just past the boundary of the compiler's WASI tag" do
      it "requires the exact tag and target before allowing partitioning" do
        context = LLVM::Context.new
        mod = parse_ir_module(context, PARTITIONED_IR)
        mod.append_inline_asm(WASI_EXCEPTION_TAG)
        mod.can_be_split?.should be_false
        plan_wasi_parts(mod).should be_nil
        {"wasm32-unknown-unknown", "wasm64-unknown-wasi", "aarch64-apple-darwin"}.each do |triple|
          mod.target = triple
          original = mod.to_s
          mod.can_be_split?.should be_false
          plan_wasi_parts(mod).should be_nil
          mod.to_s.should eq(original)
        end
        mod.target = "wasm32-unknown-wasi"
        mod.can_be_split?.should eq({{ !LibLLVM::IS_LT_170 }})
        mod.append_inline_asm(".globl another\n")
        original = mod.to_s
        mod.can_be_split?.should be_false
        plan_wasi_parts(mod).should be_nil
        mod.to_s.should eq(original)
      ensure
        context.try(&.dispose)
      end
    end
  end
end
