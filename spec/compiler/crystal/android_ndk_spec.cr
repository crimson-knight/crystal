require "spec"
require "compiler/requires"
require "../../support/tempfile"

# Writes an NDK with *revision* (and *release_name*) into *path*, with a clang
# for this host when *with_clang* is true.
private def write_ndk(path : String, revision : String, release_name : String? = nil, with_clang : Bool = true) : Nil
  Dir.mkdir_p(path)
  File.open(File.join(path, "source.properties"), "w") do |file|
    file.puts "Pkg.Desc = Android NDK"
    file.puts "Pkg.Revision = #{revision}"
    file.puts "Pkg.ReleaseName = #{release_name}" if release_name
  end
  return unless with_clang

  bin_path = File.join(path, "toolchains", "llvm", "prebuilt", Crystal::AndroidNDK.host_tag, "bin")
  Dir.mkdir_p(bin_path)
  File.write(File.join(bin_path, "clang"), "clang #{revision}\n")
end

# The specs search only the folders they make (no fixed roots or NDK folders).
private NO_FIXED_ROOTS = [] of String

private def sha256_of(path : String) : String
  File.open(path, "rb") { |file| Crystal::Digest::SHA256.new.update(file).final.hexstring }
end

describe Crystal::AndroidNDK do
  describe ".read" do
    it "reads the revision and release name from source.properties" do
      with_tempfile("ndk-read") do |path|
        write_ndk(path, "28.2.13676358", "r28c")

        ndk = Crystal::AndroidNDK.read(path).should_not be_nil
        ndk.revision.should eq("28.2.13676358")
        ndk.release_name.should eq("r28c")
      end
    end

    it "returns nil for a folder that holds no NDK" do
      with_tempfile("ndk-read-empty") do |path|
        Dir.mkdir_p(path)

        Crystal::AndroidNDK.read(path).should be_nil
      end
    end
  end

  describe ".find" do
    it "chooses the newest installed NDK by version, not by folder order" do
      with_tempfile("ndk-sdk-newest") do |sdk_path|
        write_ndk(File.join(sdk_path, "ndk", "9.9.1"), "9.9.1")
        write_ndk(File.join(sdk_path, "ndk", "28.2.13676358"), "28.2.13676358")
        write_ndk(File.join(sdk_path, "ndk", "27.0.12077973"), "27.0.12077973")

        ndk = Crystal::AndroidNDK.find({"ANDROID_HOME" => sdk_path}, NO_FIXED_ROOTS, NO_FIXED_ROOTS)
        ndk.revision.should eq("28.2.13676358")
        ndk.clang_path.should eq(File.join(sdk_path, "ndk", "28.2.13676358", "toolchains", "llvm", "prebuilt", Crystal::AndroidNDK.host_tag, "bin", "clang"))
      end
    end

    it "chooses the NDK ANDROID_NDK_VERSION names, by revision or release name" do
      with_tempfile("ndk-sdk-requested") do |sdk_path|
        write_ndk(File.join(sdk_path, "ndk", "28.2.13676358"), "28.2.13676358", "r28c")
        write_ndk(File.join(sdk_path, "ndk", "27.0.12077973"), "27.0.12077973", "r27")

        Crystal::AndroidNDK.find({"ANDROID_HOME" => sdk_path, "ANDROID_NDK_VERSION" => "27.0.12077973"}, NO_FIXED_ROOTS, NO_FIXED_ROOTS).revision.should eq("27.0.12077973")
        Crystal::AndroidNDK.find({"ANDROID_HOME" => sdk_path, "ANDROID_NDK_VERSION" => "r28c"}, NO_FIXED_ROOTS, NO_FIXED_ROOTS).revision.should eq("28.2.13676358")
      end
    end

    it "names the installed versions when the requested one is missing" do
      with_tempfile("ndk-sdk-missing") do |sdk_path|
        write_ndk(File.join(sdk_path, "ndk", "28.2.13676358"), "28.2.13676358")

        expect_raises(Crystal::AndroidNDK::Error, "ANDROID_NDK_VERSION asks for Android NDK 26.1.10909125, but the installed NDKs are: 28.2.13676358") do
          Crystal::AndroidNDK.find({"ANDROID_HOME" => sdk_path, "ANDROID_NDK_VERSION" => "26.1.10909125"}, NO_FIXED_ROOTS, NO_FIXED_ROOTS)
        end
      end
    end

    it "uses the NDK ANDROID_NDK_HOME names" do
      with_tempfile("ndk-home") do |ndk_path|
        write_ndk(ndk_path, "27.0.12077973")

        Crystal::AndroidNDK.find({"ANDROID_NDK_HOME" => ndk_path}, NO_FIXED_ROOTS, NO_FIXED_ROOTS).path.should eq(ndk_path)
      end
    end

    it "refuses an ANDROID_NDK_HOME whose version differs from ANDROID_NDK_VERSION" do
      with_tempfile("ndk-home-mismatch") do |ndk_path|
        write_ndk(ndk_path, "27.0.12077973")

        expect_raises(Crystal::AndroidNDK::Error, "NDK 27.0.12077973, but ANDROID_NDK_VERSION asks for 28.2.13676358") do
          Crystal::AndroidNDK.find({"ANDROID_NDK_HOME" => ndk_path, "ANDROID_NDK_VERSION" => "28.2.13676358"}, NO_FIXED_ROOTS, NO_FIXED_ROOTS)
        end
      end
    end

    it "refuses an NDK with no clang for this host" do
      with_tempfile("ndk-no-clang") do |ndk_path|
        write_ndk(ndk_path, "28.2.13676358", with_clang: false)

        expect_raises(Crystal::AndroidNDK::Error, "has no clang for this host") do
          Crystal::AndroidNDK.find({"ANDROID_NDK_HOME" => ndk_path}, NO_FIXED_ROOTS, NO_FIXED_ROOTS)
        end
      end
    end

    it "checks the clang against CRYSTAL_ANDROID_NDK_CLANG_SHA256" do
      with_tempfile("ndk-clang-hash") do |ndk_path|
        write_ndk(ndk_path, "28.2.13676358")
        clang_hash = sha256_of(Crystal::AndroidNDK.new(ndk_path, "28.2.13676358").clang_path)

        Crystal::AndroidNDK.find({"ANDROID_NDK_HOME" => ndk_path, "CRYSTAL_ANDROID_NDK_CLANG_SHA256" => clang_hash.upcase}, NO_FIXED_ROOTS, NO_FIXED_ROOTS).revision.should eq("28.2.13676358")
        expect_raises(Crystal::AndroidNDK::Error, "but CRYSTAL_ANDROID_NDK_CLANG_SHA256 expects #{"0" * 64}") do
          Crystal::AndroidNDK.find({"ANDROID_NDK_HOME" => ndk_path, "CRYSTAL_ANDROID_NDK_CLANG_SHA256" => "0" * 64}, NO_FIXED_ROOTS, NO_FIXED_ROOTS)
        end
      end
    end

    it "prefers a stable NDK over a newer prerelease when no version is asked for" do
      with_tempfile("ndk-sdk-prerelease") do |sdk_path|
        write_ndk(File.join(sdk_path, "ndk", "28.0.12433566-beta1"), "28.0.12433566-beta1")
        write_ndk(File.join(sdk_path, "ndk", "27.2.12479018"), "27.2.12479018")

        Crystal::AndroidNDK.find({"ANDROID_HOME" => sdk_path}, NO_FIXED_ROOTS, NO_FIXED_ROOTS).revision.should eq("27.2.12479018")
      end
    end

    it "names the installed NDKs whose versions it cannot order" do
      with_tempfile("ndk-sdk-unordered") do |sdk_path|
        write_ndk(File.join(sdk_path, "ndk", "custom"), "custom-build")

        expect_raises(Crystal::AndroidNDK::Error, "No installed Android NDK has a version this compiler can order (custom-build)") do
          Crystal::AndroidNDK.find({"ANDROID_HOME" => sdk_path}, NO_FIXED_ROOTS, NO_FIXED_ROOTS)
        end
      end
    end

    it "finds the NDK in an SDK's legacy ndk-bundle folder" do
      with_tempfile("ndk-sdk-bundle") do |sdk_path|
        write_ndk(File.join(sdk_path, "ndk-bundle"), "21.4.7075529")

        Crystal::AndroidNDK.find({"ANDROID_HOME" => sdk_path}, NO_FIXED_ROOTS, NO_FIXED_ROOTS).revision.should eq("21.4.7075529")
      end
    end

    it "reads ANDROID_NDK_HOME before ANDROID_NDK_ROOT and NDK_HOME" do
      with_tempfile("ndk-home-first", "ndk-root-second", "ndk-home-third") do |first_path, second_path, third_path|
        write_ndk(first_path, "28.2.13676358")
        write_ndk(second_path, "27.2.12479018")
        write_ndk(third_path, "26.1.10909125")

        Crystal::AndroidNDK.find({"ANDROID_NDK_HOME" => first_path, "ANDROID_NDK_ROOT" => second_path, "NDK_HOME" => third_path}, NO_FIXED_ROOTS, NO_FIXED_ROOTS).path.should eq(first_path)
        Crystal::AndroidNDK.find({"ANDROID_NDK_ROOT" => second_path, "NDK_HOME" => third_path}, NO_FIXED_ROOTS, NO_FIXED_ROOTS).path.should eq(second_path)
      end
    end

    it "refuses an ANDROID_NDK_HOME that holds no NDK" do
      with_tempfile("ndk-home-empty") do |ndk_path|
        Dir.mkdir_p(ndk_path)

        expect_raises(Crystal::AndroidNDK::Error, "which holds no Android NDK") do
          Crystal::AndroidNDK.find({"ANDROID_NDK_HOME" => ndk_path}, NO_FIXED_ROOTS, NO_FIXED_ROOTS)
        end
      end
    end

    it "returns nil from .find? when no NDK is found" do
      with_tempfile("ndk-home-missing") do |ndk_path|
        Crystal::AndroidNDK.find?({"ANDROID_NDK_HOME" => ndk_path}).should be_nil
      end
    end

    it "explains how to install an NDK when none is found" do
      with_tempfile("ndk-none") do |empty_home|
        Dir.mkdir_p(empty_home)

        expect_raises(Crystal::AndroidNDK::Error, "no NDK was found") do
          Crystal::AndroidNDK.choose(Crystal::AndroidNDK.list_of_installed([File.join(empty_home, "ndk")]), nil)
        end
      end
    end
  end

  describe ".list_of_search_roots" do
    it "searches the SDK folders the environment names first" do
      list_of_roots = Crystal::AndroidNDK.list_of_search_roots({"ANDROID_HOME" => "/sdk/a", "ANDROID_SDK_ROOT" => "/sdk/b", "HOME" => "/home/me"})
      list_of_roots.first(2).should eq(["/sdk/a/ndk", "/sdk/b/ndk"])
      list_of_roots.last(Crystal::AndroidNDK::LIST_OF_FIXED_SEARCH_ROOTS.size).should eq(Crystal::AndroidNDK::LIST_OF_FIXED_SEARCH_ROOTS)
    end
  end
end
