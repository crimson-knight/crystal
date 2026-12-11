require "spec"
require "compiler/requires"

private def flags_of(triple : String) : Set(String)
  program = Crystal::Program.new
  program.codegen_target = Crystal::Codegen::Target.new(triple)
  program.flags
end

describe "Crystal::Program#flags on WASI" do
  it "sets without_mt for wasm32-wasi, which has no threads" do
    flags_of("wasm32-wasi").should contain("without_mt")
  end

  it "sets without_mt for wasm32-wasip1, the same target by its newer name" do
    flags_of("wasm32-wasip1").should contain("without_mt")
  end

  it "leaves without_mt out for targets with threads" do
    flags_of("x86_64-unknown-linux-gnu").should_not contain("without_mt")
    flags_of("aarch64-apple-darwin").should_not contain("without_mt")
  end
end
