require "spec"
require "compiler/requires"

private alias Target = Crystal::Codegen::Target

describe Crystal::Codegen::Target do
  it "parses incomplete triples" do
    target = Target.new("x86_64-linux-gnu")
    target.to_s.should eq("x86_64-unknown-linux-gnu")
    target.pointer_bit_width.should eq(64)
    target.linux?.should be_true
    target.unix?.should be_true
    target.gnu?.should be_true
  end

  it "normalizes triples" do
    Target.new("i686-unknown-linux-gnu").to_s.should eq("i386-unknown-linux-gnu")
    Target.new("amd64-unknown-openbsd").to_s.should eq("x86_64-unknown-openbsd")
    Target.new("arm64-apple-darwin20.2.0").to_s.should eq("aarch64-apple-darwin20.2.0")
    Target.new("x86_64-suse-linux").to_s.should eq("x86_64-suse-linux-gnu")
  end

  it "parses freebsd version" do
    Target.new("x86_64-unknown-linux-gnu").freebsd_version.should be_nil
    Target.new("x86_64-unknown-freebsd8.0").freebsd_version.should eq(8)
    Target.new("x86_64-unknown-freebsd11.0").freebsd_version.should eq(11)
  end

  it "joins feature lists with a comma" do
    Target.join_features("+simd128", "+exception-handling,+bulk-memory").should eq("+simd128,+exception-handling,+bulk-memory")
    Target.join_features("", "+vfp2").should eq("+vfp2")
    Target.join_features("+neon", "").should eq("+neon")
    Target.join_features("+simd128,", "+bulk-memory").should eq("+simd128,+bulk-memory")
    Target.join_features(" +a , ,+b", ",+c").should eq("+a,+b,+c")
  end

  it "names the portable baseline CPU of each target" do
    Target.new("x86_64-unknown-linux-gnu").baseline_cpu.should eq("generic")
    Target.new("x86_64-unknown-linux-musl").baseline_cpu.should eq("generic")
    Target.new("x86_64-apple-macosx").baseline_cpu.should eq("generic")
    Target.new("aarch64-unknown-linux-gnu").baseline_cpu.should eq("generic")
    Target.new("aarch64-apple-darwin").baseline_cpu.should eq("apple-m1")
    Target.new("arm64-apple-darwin20.2.0").baseline_cpu.should eq("apple-m1")
    Target.new("i686-unknown-linux-gnu").baseline_cpu.should eq("")
    Target.new("wasm32-unknown-wasi").baseline_cpu.should eq("")
  end

  it "creates the target machine for the baseline CPU, never the host CPU, when none is given" do
    Target.new("x86_64-unknown-linux-gnu").to_target_machine.cpu.should eq("generic")
    Target.new("aarch64-apple-darwin").to_target_machine.cpu.should eq("apple-m1")
    Target.new("aarch64-unknown-linux-gnu").to_target_machine("neoverse-v2").cpu.should eq("neoverse-v2")
  end
end
