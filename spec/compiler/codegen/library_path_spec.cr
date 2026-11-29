require "spec"
require "compiler/requires"
require "../../support/env"
require "../../support/tempfile"

private def program_for(triple : String) : Crystal::Program
  program = Crystal::Program.new
  program.codegen_target = Crystal::Codegen::Target.new(triple)
  program
end

describe Crystal::CrystalLibraryPath do
  # `CRYSTAL_WASM_LIBS` holds wasm32 archives (libgc.a, libc.a, ...). On the
  # shared library path a native link would pick them up and fail.
  it "leaves CRYSTAL_WASM_LIBS out of the library path every target shares" do
    with_tempfile("wasm32-libs") do |wasm_libs|
      Dir.mkdir_p(wasm_libs)
      with_env("CRYSTAL_WASM_LIBS": wasm_libs) do
        Crystal::CrystalLibraryPath.default_paths.should_not contain(wasm_libs)
      end
    end
  end

  it "leaves the WASI SDK sysroot out of the library path every target shares" do
    with_tempfile("wasi-sdk") do |wasi_sdk|
      sysroot_lib = File.join(wasi_sdk, "share", "wasi-sysroot", "lib", "wasm32-wasi")
      Dir.mkdir_p(sysroot_lib)
      with_env("WASI_SDK_PATH": wasi_sdk) do
        Crystal::CrystalLibraryPath.default_paths.should_not contain(sysroot_lib)
      end
    end
  end

  it "adds CRYSTAL_WASM_LIBS to wasm32 link flags only" do
    with_tempfile("wasm32-libs") do |wasm_libs|
      Dir.mkdir_p(wasm_libs)
      with_env("CRYSTAL_WASM_LIBS": wasm_libs) do
        program_for("wasm32-unknown-wasi").lib_flags.should contain("-L#{wasm_libs}")
        program_for("aarch64-apple-darwin").lib_flags.should_not contain(wasm_libs)
        program_for("x86_64-linux-gnu").lib_flags.should_not contain(wasm_libs)
      end
    end
  end
end

describe "Crystal::CrystalLibraryPath.target_gc_name" do
  it "names the folder of each target the compiler ships a collector for" do
    Crystal::CrystalLibraryPath.target_gc_name(Crystal::Codegen::Target.new("arm64-apple-ios16.0-simulator")).should eq("ios-simulator")
    Crystal::CrystalLibraryPath.target_gc_name(Crystal::Codegen::Target.new("arm64-apple-ios16.0")).should eq("ios")
    Crystal::CrystalLibraryPath.target_gc_name(Crystal::Codegen::Target.new("aarch64-linux-android26")).should eq("android-arm64")
  end

  it "names no folder for the host's own targets" do
    Crystal::CrystalLibraryPath.target_gc_name(Crystal::Codegen::Target.new("arm64-apple-macosx13.0")).should be_nil
    Crystal::CrystalLibraryPath.target_gc_name(Crystal::Codegen::Target.new("aarch64-linux-gnu")).should be_nil
    Crystal::CrystalLibraryPath.target_gc_name(Crystal::Codegen::Target.new("x86_64-apple-ios16.0-simulator")).should be_nil
  end
end

describe "Crystal::CrystalLibraryPath.target_gc_path" do
  it "returns the target's folder beside the compiler when it holds a libgc.a" do
    with_tempfile("target-gc-origin") do |origin|
      gc_path = File.join(origin, "gc", "ios-simulator")
      Dir.mkdir_p(gc_path)
      File.write(File.join(gc_path, "libgc.a"), "")

      target = Crystal::Codegen::Target.new("arm64-apple-ios16.0-simulator")
      Crystal::CrystalLibraryPath.target_gc_path(target, origin).should eq(gc_path)
    end
  end

  it "returns nil when the target's folder holds no libgc.a" do
    with_tempfile("target-gc-empty-origin") do |origin|
      Dir.mkdir_p(File.join(origin, "gc", "android-arm64"))

      target = Crystal::Codegen::Target.new("aarch64-linux-android26")
      Crystal::CrystalLibraryPath.target_gc_path(target, origin).should be_nil
    end
  end

  it "returns nil for a target the compiler ships no collector for" do
    with_tempfile("target-gc-host-origin") do |origin|
      Dir.mkdir_p(File.join(origin, "gc", "lib"))
      File.write(File.join(origin, "gc", "lib", "libgc.a"), "")

      target = Crystal::Codegen::Target.new("arm64-apple-macosx13.0")
      Crystal::CrystalLibraryPath.target_gc_path(target, origin).should be_nil
    end
  end
end

describe "Crystal::Program#host_pkg_config_describes_target?" do
  it "is true for the host's own target" do
    program_for(Crystal::Config.host_target.to_s).host_pkg_config_describes_target?.should be_true
  end

  {% unless flag?(:ios) %}
    it "is false for an iOS program built on another operating system" do
      program_for("arm64-apple-ios16.0-simulator").host_pkg_config_describes_target?.should be_false
      program_for("arm64-apple-ios16.0").host_pkg_config_describes_target?.should be_false
    end
  {% end %}

  {% unless flag?(:android) %}
    it "is false for an Android program built on another operating system" do
      program_for("aarch64-linux-android26").host_pkg_config_describes_target?.should be_false
    end
  {% end %}
end
