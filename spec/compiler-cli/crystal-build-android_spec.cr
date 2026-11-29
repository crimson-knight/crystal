require "./spec_helper"

# Whether an Android NDK the compiler finds by itself is installed: one named
# by ANDROID_NDK_HOME, or one in the Homebrew `android-commandlinetools` SDK.
private def android_ndk_installed? : Bool
  return true if ENV["ANDROID_NDK_HOME"]?.presence

  root = "/opt/homebrew/share/android-commandlinetools/ndk"
  Dir.exists?(root) && Dir.children(root).any? { |child| File.file?(File.join(root, child, "source.properties")) }
end

# The NDK prebuilt toolchain folder name for this host.
private ANDROID_NDK_HOST_TAG = {{ flag?(:darwin) ? "darwin-x86_64" : "linux-x86_64" }}

# The environment of a build that must not see the host's NDK choices.
private def environment_without_ndk_choice(ndk_home : String) : Hash(String, String?)
  {"ANDROID_NDK_HOME" => ndk_home, "ANDROID_NDK_ROOT" => nil, "NDK_HOME" => nil,
   "ANDROID_NDK_VERSION" => nil, "CRYSTAL_ANDROID_NDK_CLANG_SHA256" => nil} of String => String?
end

# Writes an NDK with a stand-in clang into *path* and returns the clang's path.
private def write_stand_in_ndk(path : String) : String
  Dir.mkdir_p(path)
  File.write(File.join(path, "source.properties"), "Pkg.Revision = 28.2.13676358\n")
  bin_path = File.join(path, "toolchains", "llvm", "prebuilt", ANDROID_NDK_HOST_TAG, "bin")
  Dir.mkdir_p(bin_path)
  clang_path = File.join(bin_path, "clang")
  File.write(clang_path, "#!/bin/sh\nexit 1\n")
  File.chmod(clang_path, 0o755)
  clang_path
end

describe "`crystal build --target aarch64-linux-android26`" do
  it "prints a link command with -ldl, not the device's libdl path" do
    with_tempfile("android-print") do |output_path|
      begin
        result = Process.capture_result(crystal, "build", "--cross-compile", "--shared", "-Dgc_none",
          "--target", "aarch64-linux-android26", "-o", output_path, fixture_path("android-shared.cr"))
        result.should be_success

        result.output.should contain("-ldl")
        result.output.should contain("--target=aarch64-linux-android26")
        result.output.should_not contain("/system/lib64/libdl.so")
      ensure
        File.delete?("#{output_path}.o")
      end
    end
  end

  it "names the NDK's clang in the printed command when an NDK is installed" do
    with_tempfile("android-print-ndk", "android-print-ndk-out") do |ndk_path, output_path|
      begin
        clang_path = write_stand_in_ndk(ndk_path)
        result = Process.capture_result(crystal, "build", "--cross-compile", "--prelude=empty",
          "--target", "aarch64-linux-android26", "-o", output_path, fixture_path("android-empty.cr"),
          env: environment_without_ndk_choice(ndk_path))
        result.should be_success

        result.output.lines.last.should start_with("#{clang_path} ")
      ensure
        File.delete?("#{output_path}.o")
      end
    end
  end

  it "names plain clang in the printed command when no NDK is found" do
    with_tempfile("android-print-no-ndk", "android-print-no-ndk-out") do |ndk_path, output_path|
      begin
        Dir.mkdir_p(ndk_path)
        result = Process.capture_result(crystal, "build", "--cross-compile", "--prelude=empty",
          "--target", "aarch64-linux-android26", "-o", output_path, fixture_path("android-empty.cr"),
          env: environment_without_ndk_choice(ndk_path))
        result.should be_success

        result.output.lines.last.should start_with("clang ")
      ensure
        File.delete?("#{output_path}.o")
      end
    end
  end

  it "stops with a message when ANDROID_NDK_HOME holds no NDK" do
    with_tempfile("android-no-ndk-home", "android-no-ndk") do |ndk_home, output_path|
      Dir.mkdir_p(ndk_home)
      result = Process.capture_result(crystal, "build", "--prelude=empty", "--shared",
        "--target", "aarch64-linux-android26", "-o", output_path, fixture_path("android-empty.cr"),
        env: {"ANDROID_NDK_HOME" => ndk_home})

      result.should be_failure
      result.error.should contain("which holds no Android NDK")
      File.exists?(output_path).should be_false
    end
  end

  it "links a shared library from the host through the NDK with no extra flags" do
    pending! "no Android NDK (set ANDROID_NDK_HOME or install one with sdkmanager)" unless android_ndk_installed?

    with_tempfile("android-link") do |output_path|
      # The compiler finds the NDK itself; only pins that could refuse it are cleared.
      result = Process.capture_result(crystal, "build", "--shared", "-Dgc_none",
        "--target", "aarch64-linux-android26", "-o", output_path, fixture_path("android-shared.cr"),
        env: {"ANDROID_NDK_VERSION" => nil, "CRYSTAL_ANDROID_NDK_CLANG_SHA256" => nil} of String => String?)
      result.should be_success

      File.open(output_path, "rb") { |file| file.read_string(4) }.should eq("\u007FELF")
    end
  end
end
