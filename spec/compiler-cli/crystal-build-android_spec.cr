require "./spec_helper"

# The Android NDK a link may use on this machine: ANDROID_NDK_HOME, or the
# Homebrew `android-commandlinetools` SDK's newest NDK, or nil.
private def installed_android_ndk : String?
  if ndk_home = ENV["ANDROID_NDK_HOME"]?.presence
    return ndk_home
  end

  root = "/opt/homebrew/share/android-commandlinetools/ndk"
  return unless Dir.exists?(root)

  Dir.children(root).sort.reverse.each do |child|
    path = File.join(root, child)
    return path if File.file?(File.join(path, "source.properties"))
  end
  nil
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
    ndk_path = installed_android_ndk
    pending! "no Android NDK (set ANDROID_NDK_HOME or install one with sdkmanager)" unless ndk_path

    with_tempfile("android-link") do |output_path|
      result = Process.capture_result(crystal, "build", "--shared", "-Dgc_none",
        "--target", "aarch64-linux-android26", "-o", output_path, fixture_path("android-shared.cr"),
        env: {"ANDROID_NDK_HOME" => ndk_path})
      result.should be_success

      File.open(output_path, "rb") { |file| file.read_string(4) }.should eq("\u007FELF")
    end
  end
end
