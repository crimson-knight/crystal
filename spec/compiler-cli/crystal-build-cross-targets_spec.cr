# crystal: strict
require "./spec_helper"

describe "Cross-compile target selection" do
  it "prints the Android API level in the target passed to clang" do
    with_tempfile("android-target") do |output|
      result = Process.capture_result(crystal, "build", "--cross-compile", "--prelude=empty",
        "--target", "aarch64-linux-android31", "-o", output, fixture_path("android-empty.cr"))
      result.should be_success
      result.output.should contain("--target=aarch64-linux-android31")
    end
  end

  it "prints the iOS SDK and the original Apple target" do
    with_tempfile("ios-target") do |output|
      result = Process.capture_result(crystal, "build", "--cross-compile", "--prelude=empty",
        "--target", "aarch64-apple-ios15.0", "-o", output, fixture_path("android-empty.cr"))
      result.should be_success
      result.output.should contain("xcrun --sdk iphoneos clang")
      result.output.should contain("-target aarch64-apple-ios15.0")
    end
  end
end
