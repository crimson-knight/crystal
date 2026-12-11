require "../spec_helper"

describe "Code gen: TargetFeature annotation" do
  it "can target optional CPU features" do
    {% if compare_versions(Crystal::LLVM_VERSION, "13.0.0") < 0 %} pending! "requires LLVM 13+" {% end %}

    compile(<<-CRYSTAL, target: "aarch64-darwin")
      @[TargetFeature("+sve,+sve2")]
      def sve2_smoke_test : Nil
        asm("ext z0.b, { z1.b, z2.b }, #0" :::: "volatile")
        nil
      end

      sve2_smoke_test
      CRYSTAL
  end

  it "can optimize code for a specific CPU" do
    {% if compare_versions(Crystal::LLVM_VERSION, "13.0.0") < 0 %} pending! "requires LLVM 13+" {% end %}

    # unlike the ARM backend, the X86 backend doesn't validate assembly
    # instructions, but the LLVM intrinsics are validated so we use one
    compile(<<-CRYSTAL, target: "x86_64-linux-gnu")
      lib LibIntrinsics
        fun x86_avx_vzeroall = "llvm.x86.avx.vzeroall"
      end

      @[TargetFeature(cpu: "x86-64-v3")]
      def x86_vzeroall : Nil
        LibIntrinsics.x86_avx_vzeroall
      end

      x86_vzeroall
      CRYSTAL
  end

  it "can target optional CPU features and optimize code for a specific CPU" do
    {% if compare_versions(Crystal::LLVM_VERSION, "13.0.0") < 0 %} pending! "requires LLVM 13+" {% end %}

    compile(<<-CRYSTAL, target: "aarch64-darwin")
      @[TargetFeature("+sve,+sve2", cpu: "apple-m1")]
      def sve2_smoke_test : Nil
        asm("ext z0.b, { z1.b, z2.b }, #0" :::: "volatile")
        nil
      end

      sve2_smoke_test
      CRYSTAL
  end
end

describe "Code gen: TargetFeature annotation with --mattr" do
  it "keeps the target machine's features in front of the annotation's" do
    with_tempfile("target_feature_mattr") do |directory|
      Dir.mkdir_p(directory)
      compiler = create_spec_compiler
      compiler.prelude = "empty"
      compiler.stdout = IO::Memory.new
      compiler.cross_compile = true
      compiler.codegen_target = Crystal::Codegen::Target.new("x86_64-linux-gnu")
      compiler.mattr = "+popcnt"
      compiler.single_module = true
      compiler.emit_targets = Crystal::Compiler::EmitTarget::LLVM_IR
      source = Crystal::Compiler::Source.new("file0.cr", <<-CRYSTAL)
        @[TargetFeature("+bmi2,+adx")]
        def wide_multiply(value : UInt64) : UInt64
          value &* value
        end

        wide_multiply(3_u64)
        CRYSTAL
      compiler.compile(source, File.join(directory, "program"))

      ir = Dir.glob(File.join(directory, "*.ll")).join { |path| File.read(path) }
      ir.should contain(%("target-features"="+popcnt,+bmi2,+adx"))
    end
  end
end
