require "spec"
require "llvm"

{% skip_file if LibLLVM::IS_LT_170 %}

private def with_two_part_plan(&)
  context = LLVM::Context.new
  ir = <<-LLVM
    define void @aaa_root() { ret void }
    define void @zzz_root() { ret void }
    LLVM
  file = File.tempfile("two_parts", ".ll", &.print(ir))
  mod = context.parse_ir(LLVM::MemoryBuffer.from_file(file.path))
  plan = mod.plan_partitions(2, cluster_share: 1.0, import_instruction_limit: 64, import_depth: 4,
    local_import_instruction_limit: 64, wider_import_instruction_limit: 320, import_limit_decay: 0.7)
  fail "the module was not split" unless plan
  yield plan
ensure
  plan.try(&.dispose)
  context.try(&.dispose)
  file.try(&.delete)
end

describe LLVM::PartitionPlan do
  describe "#bitcode_bytesize" do
    it "reports a positive promoted bitcode size" do
      with_two_part_plan do |plan|
        plan.bitcode_bytesize.should be > 0
      end
    end

    context "at the boundary" do
      it "keeps the same size through the final read" do
        with_two_part_plan do |plan|
          size = plan.bitcode_bytesize
          size.should be_a(UInt64)
          context, mod, _ = plan.load_part(1)
          begin
            plan.bitcode_bytesize.should eq(size)
            plan.dispose
            mod.to_s.should contain("define void @zzz_root(")
          ensure
            context.dispose
          end
        end
      end
    end

    context "just past the boundary" do
      it "rejects access after the first and repeated disposals" do
        with_two_part_plan do |plan|
          plan.bitcode_bytesize.should be > 0
          2.times do
            plan.dispose
            expect_raises(LLVM::PartitionPlan::Error, "BUG: release partition plan was disposed") { plan.bitcode_bytesize }
          end
        end
      end
    end
  end

  describe "#part_bitcode" do
    it "returns the bitcode for the requested root" do
      with_two_part_plan do |plan|
        buffer = plan.part_bitcode(0)
        context = LLVM::Context.new
        begin
          LLVM::Module.parse(buffer, context).to_s.should contain("define void @aaa_root(")
        ensure
          buffer.dispose
          context.dispose
        end
      end
    end

    context "at the boundary" do
      it "reads the final partition" do
        with_two_part_plan do |plan|
          buffer = plan.part_bitcode(1)
          context = LLVM::Context.new
          begin
            LLVM::Module.parse(buffer, context).to_s.should contain("define void @zzz_root(")
          ensure
            buffer.dispose
            context.dispose
          end
        end
      end
    end

    context "just past the boundary" do
      it "rejects invalid indices and a disposed plan" do
        with_two_part_plan do |plan|
          expect_raises(ArgumentError, "release partition index cannot be negative: -1") { plan.part_bitcode(-1) }
          expect_raises(LLVM::PartitionPlan::Error, "BUG: failed to read release partition 2: no such release partition") { plan.part_bitcode(2) }
          expect_raises(LLVM::PartitionPlan::Error, "failed to read release partition 2147483647: no such release partition") { plan.part_bitcode(Int32::MAX) }
          expect_raises(LLVM::PartitionPlan::Error, "failed to read release partition 2: no such release partition") { plan.part_bitcode(2_u32) }
          expect_raises(LLVM::PartitionPlan::Error, "failed to read release partition 4294967295: no such release partition") { plan.part_bitcode(UInt32::MAX) }
          plan.dispose
          expect_raises(LLVM::PartitionPlan::Error, "BUG: release partition plan was disposed") { plan.part_bitcode(0_u32) }
          expect_raises(LLVM::PartitionPlan::Error, "BUG: release partition plan was disposed") { plan.part_bitcode(0) }
        end
      end
    end
  end

  describe "#load_part" do
    it "returns the requested root without a digest when hashing is off" do
      with_two_part_plan do |plan|
        context, mod, digest = plan.load_part(0, hashes: false)
        begin
          mod.to_s.should contain("define void @aaa_root(")
          digest.should be_nil
        ensure
          context.dispose
        end
      end
    end

    context "at the boundary" do
      it "matches the bitcode IR and BLAKE3 digest at both ends of the plan" do
        with_two_part_plan do |plan|
          {0_u32, 1_u32}.each do |index|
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
        end
      end
    end

    context "just past the boundary" do
      it "rejects invalid indices and a disposed plan even without hashing" do
        with_two_part_plan do |plan|
          expect_raises(ArgumentError, "release partition index cannot be negative: -1") { plan.load_part(-1) }
          expect_raises(LLVM::PartitionPlan::Error, "BUG: failed to read release partition 2: no such release partition") { plan.load_part(2) }
          expect_raises(LLVM::PartitionPlan::Error, "BUG: failed to read release partition 2: no such release partition") { plan.load_part(2, hashes: false) }
          expect_raises(LLVM::PartitionPlan::Error, "failed to read release partition 2147483647: no such release partition") { plan.load_part(Int32::MAX) }
          expect_raises(LLVM::PartitionPlan::Error, "failed to read release partition 2: no such release partition") { plan.load_part(2_u32) }
          expect_raises(LLVM::PartitionPlan::Error, "failed to read release partition 4294967295: no such release partition") { plan.load_part(UInt32::MAX) }
          plan.dispose
          expect_raises(LLVM::PartitionPlan::Error, "BUG: release partition plan was disposed") { plan.load_part(0_u32) }
          expect_raises(LLVM::PartitionPlan::Error, "BUG: release partition plan was disposed") { plan.load_part(0) }
          expect_raises(LLVM::PartitionPlan::Error, "BUG: release partition plan was disposed") { plan.load_part(0, hashes: false) }
        end
      end
    end
  end
end
