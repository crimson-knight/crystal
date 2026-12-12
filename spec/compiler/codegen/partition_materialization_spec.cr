require "../../spec_helper"

{% skip_file if LibLLVM::IS_LT_170 || !(flag?(:darwin) || (flag?(:linux) && !flag?(:android))) %}

# Two equal clusters give one definition to each part. An empty module
# cannot produce a plan, even with two partitions requested.
private def with_partition_unit(*, empty = false, straight_through = false, &)
  with_tempfile("partition_unit") do |directory|
    Dir.mkdir_p(directory)
    compiler = Crystal::Compiler.new
    compiler.release!
    compiler.straight_through = straight_through
    context = LLVM::Context.new
    begin
      path = File.join(directory, "unit.ll")
      File.write(path, empty ? "" : "define i32 @a() { ret i32 1 }\ndefine i32 @b() { ret i32 2 }\n")
      mod = context.parse_ir(LLVM::MemoryBuffer.from_file(path))
      unit = Crystal::Compiler::CompilationUnit.new(compiler, Crystal::Program.new, "unit", mod, directory, true, 2)
      yield unit
    ensure
      context.dispose
    end
  end
end

describe Crystal::Compiler::CompilationUnit do
  describe "#compile" do
    it "emits both objects from a two-part module" do
      with_partition_unit do |unit|
        unit.compile
        unit.object_names.size.should eq(2)
        unit.object_names.each { |path| File.size(path).should be > 0 }
      end
    end

    context "at the boundary" do
      it "produces identical objects with and without hashes at the minimum split" do
        expected = with_partition_unit do |unit|
          unit.compile
          unit.object_names.map { |path| File.read(path) }
        end
        with_partition_unit(straight_through: true) do |unit|
          unit.compile
          unit.object_names.map { |path| File.read(path) }.should eq(expected)
        end
      end
    end

    context "just past the boundary" do
      it "rejects a module without any definitions" do
        with_partition_unit(empty: true) do |unit|
          expect_raises(Exception, "BUG: --release-units split a module that LLVM cannot split") { unit.compile }
        end
      end
    end
  end

  describe "#emit" do
    it "emits a single fresh object for an explicit output path" do
      with_partition_unit do |unit|
        output = "#{unit.object_name}-explicit"
        unit.emit(Crystal::Compiler::EmitTarget::OBJ, output, from_cache: false)
        File.size("#{output}#{unit.object_extension}").should be > 0
        unit.object_names.each { |path| File.exists?(path).should be_false }
      end
    end

    context "at the boundary" do
      it "materializes both parts when the requested object is the unit's own" do
        with_partition_unit do |unit|
          unit.emit(Crystal::Compiler::EmitTarget::OBJ, unit.object_name.rchop(unit.object_extension), from_cache: false)
          unit.object_names.size.should eq(2)
          unit.object_names.each { |path| File.size(path).should be > 0 }
        end
      end
    end

    context "just past the boundary" do
      it "reports an unsplittable module as an output error" do
        with_partition_unit(empty: true) do |unit|
          expect_raises(Crystal::CompilerError, "Could not write output file '#{unit.object_name}': BUG: --release-units split a module that LLVM cannot split") do
            unit.emit(Crystal::Compiler::EmitTarget::OBJ, unit.object_name.rchop(unit.object_extension), from_cache: false)
          end
        end
      end
    end
  end
end
