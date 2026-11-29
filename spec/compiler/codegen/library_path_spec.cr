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

describe "Crystal::CrystalLibraryPath.target_gc_name for Mac Catalyst" do
  it "names no folder: neither the device nor the simulator archive fits" do
    Crystal::CrystalLibraryPath.target_gc_name(Crystal::Codegen::Target.new("arm64-apple-ios16.0-macabi")).should be_nil
  end
end

# An origin folder that holds every target collector archive, for *block*.
private def with_target_collectors(name : String, &)
  with_tempfile(name) do |origin|
    {"ios-simulator", "ios", "android-arm64"}.each do |target_name|
      Dir.mkdir_p(File.join(origin, "gc", target_name))
      File.write(File.join(origin, "gc", target_name, "libgc.a"), "")
    end
    yield origin
  end
end

describe "Crystal::Program#bundled_collector_path" do
  it "is nil for the host's own target" do
    with_target_collectors("bundled-host") do |origin|
      program_for(Crystal::Config.host_target.to_s).bundled_collector_path(origin).should be_nil
    end
  end

  {% unless flag?(:ios) %}
    it "is the iOS folders for iOS programs built on another operating system" do
      with_target_collectors("bundled-ios") do |origin|
        program_for("arm64-apple-ios16.0-simulator").bundled_collector_path(origin).should eq(File.join(origin, "gc", "ios-simulator"))
        program_for("arm64-apple-ios16.0").bundled_collector_path(origin).should eq(File.join(origin, "gc", "ios"))
      end
    end
  {% end %}

  {% unless flag?(:android) %}
    it "is the Android folder for an arm64 Android program built on another operating system" do
      with_target_collectors("bundled-android") do |origin|
        program_for("aarch64-linux-android26").bundled_collector_path(origin).should eq(File.join(origin, "gc", "android-arm64"))
      end
    end

    it "is nil for a target the compiler ships no collector for" do
      with_target_collectors("bundled-armv7") do |origin|
        program_for("armv7-linux-androideabi26").bundled_collector_path(origin).should be_nil
      end
    end
  {% end %}

  it "is nil when the compiler was installed without the target archives" do
    with_tempfile("bundled-none") do |origin|
      Dir.mkdir_p(origin)
      program_for("aarch64-linux-android26").bundled_collector_path(origin).should be_nil
    end
  end
end

# A program for *triple* that uses the collector's `@[Link]` annotation (as
# `src/gc/boehm.cr` writes it) and one other library found through pkg-config.
private def program_linking_collector(triple : String) : Crystal::Program
  program = program_for(triple)
  program.semantic(program.normalize(Crystal::Parser.parse(<<-CRYSTAL)))
    @[Link("gc", pkg_config: "bdw-gc")]
    lib LibCollector
      fun collector_init = GC_init
    end

    @[Link("fakesysroot", pkg_config: "fakesysroot")]
    lib LibFakeSysroot
      fun fake_init = fake_init
    end

    LibCollector.collector_init
    LibFakeSysroot.fake_init
    CRYSTAL
  program
end

# Writes `bdw-gc.pc` (the host's collector) and `fakesysroot.pc` (a library in
# a target sysroot) into *pkg_config_path*.
private def write_pkg_config_files(pkg_config_path : String) : Nil
  Dir.mkdir_p(pkg_config_path)
  File.write(File.join(pkg_config_path, "bdw-gc.pc"), "Name: bdw-gc\nDescription: host collector\nVersion: 8.2.12\nLibs: -L/host/bdw-gc/lib -lgc\n")
  File.write(File.join(pkg_config_path, "fakesysroot.pc"), "Name: fakesysroot\nDescription: sysroot library\nVersion: 1.0\nLibs: -L/target/sysroot/lib -lfakesysroot\n")
end

describe "Crystal::Program#lib_flags with target collectors" do
  {% unless flag?(:ios) %}
    it "puts the iOS Simulator collector's folder first and links it by name" do
      pending! "pkg-config is not installed" unless Crystal::Program::PKG_CONFIG_PATH

      with_tempfile("lib-flags-ios-origin", "lib-flags-ios-pkgconfig") do |origin, pkg_config_path|
        gc_path = File.join(origin, "gc", "ios-simulator")
        Dir.mkdir_p(gc_path)
        File.write(File.join(gc_path, "libgc.a"), "")
        write_pkg_config_files(pkg_config_path)

        with_env("PKG_CONFIG_PATH": pkg_config_path) do
          list_of_flags = program_linking_collector("arm64-apple-ios16.0-simulator").lib_flags(false, origin).split(' ')

          list_of_flags.first.should eq("-L#{gc_path}")
          Crystal::CrystalLibraryPath.paths.each do |library_path|
            (list_of_flags.index("-L#{library_path}") || -1).should be > 0
          end
          list_of_flags.should contain("-lgc")
          list_of_flags.should_not contain("-L/host/bdw-gc/lib")
          list_of_flags.should contain("-L/target/sysroot/lib")
          list_of_flags.should contain("-lfakesysroot")
        end
      end
    end
  {% end %}

  {% unless flag?(:android) %}
    it "puts the Android collector's folder first" do
      pending! "pkg-config is not installed" unless Crystal::Program::PKG_CONFIG_PATH

      with_tempfile("lib-flags-android-origin", "lib-flags-android-pkgconfig") do |origin, pkg_config_path|
        gc_path = File.join(origin, "gc", "android-arm64")
        Dir.mkdir_p(gc_path)
        File.write(File.join(gc_path, "libgc.a"), "")
        write_pkg_config_files(pkg_config_path)

        with_env("PKG_CONFIG_PATH": pkg_config_path) do
          list_of_flags = program_linking_collector("aarch64-linux-android26").lib_flags(false, origin).split(' ')

          list_of_flags.first.should eq("-L#{gc_path}")
          list_of_flags.should contain("-lgc")
          list_of_flags.should_not contain("-L/host/bdw-gc/lib")
          list_of_flags.should contain("-lfakesysroot")
        end
      end
    end
  {% end %}

  {% unless flag?(:ios) %}
    it "keeps pkg-config's collector for iOS when the compiler has no iOS archive" do
      pending! "pkg-config is not installed" unless Crystal::Program::PKG_CONFIG_PATH

      with_tempfile("lib-flags-ios-no-archive-origin", "lib-flags-ios-no-archive-pkgconfig") do |origin, pkg_config_path|
        Dir.mkdir_p(origin)
        write_pkg_config_files(pkg_config_path)

        with_env("PKG_CONFIG_PATH": pkg_config_path) do
          lib_flags = program_linking_collector("arm64-apple-ios16.0-simulator").lib_flags(false, origin)

          lib_flags.should contain("-L/host/bdw-gc/lib -lgc")
          lib_flags.should_not contain(File.join(origin, "gc"))
        end
      end
    end
  {% end %}

  it "leaves the host's link as it was: pkg-config's collector, no target folder" do
    pending! "pkg-config is not installed" unless Crystal::Program::PKG_CONFIG_PATH

    with_tempfile("lib-flags-host-origin", "lib-flags-host-pkgconfig") do |origin, pkg_config_path|
      {"ios-simulator", "ios", "android-arm64"}.each do |name|
        Dir.mkdir_p(File.join(origin, "gc", name))
        File.write(File.join(origin, "gc", name, "libgc.a"), "")
      end
      write_pkg_config_files(pkg_config_path)

      with_env("PKG_CONFIG_PATH": pkg_config_path) do
        lib_flags = program_linking_collector(Crystal::Config.host_target.to_s).lib_flags(false, origin)

        lib_flags.should contain("-L/host/bdw-gc/lib -lgc")
        lib_flags.should_not contain(File.join(origin, "gc"))
      end
    end
  end
end
