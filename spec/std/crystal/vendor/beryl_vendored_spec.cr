require "../../spec_helper"
require "json"
require "digest/sha256"
require "../../../../src/crystal/vendor/beryl/version"

# The offline half of `scripts/vendor_beryl.rb --check`: every
# file of the vendored copy matches the sha256 its manifest pins, and no file
# anywhere under the vendor directory is there without a pin (the manifest
# itself is the one exemption). Change Beryl in its own repository and vendor it
# again; an edit made here fails this spec.
private struct VendoredFile
  include JSON::Serializable

  getter path : String = ""
  getter sha256 : String = ""
end

private struct VendoredManifest
  include JSON::Serializable

  getter source : String = ""
  getter tag : String = ""
  getter commit : String = ""
  getter tree : String = ""
  getter tag_object : String = ""
  getter tarball_sha256 : String = ""
  getter namespace : String = ""
  getter list_of_files : Array(VendoredFile) = [] of VendoredFile
end

private VENDOR_DIRECTORY = File.expand_path("../../../../src/crystal/vendor", __DIR__)

describe "the vendored Beryl" do
  manifest = VendoredManifest.from_json(File.read(File.join(VENDOR_DIRECTORY, "BERYL_VENDORED.json")))

  it "pins one tagged Beryl release under the Crystal namespace" do
    manifest.source.should eq "https://github.com/amberframework/beryl"
    manifest.tag.should match(/\Av\d+\.\d+\.\d+\z/)
    manifest.tag.should eq "v#{Crystal::Beryl::VERSION}"
    manifest.commit.should match(/\A[0-9a-f]{40}\z/)
    manifest.tree.should match(/\A[0-9a-f]{40}\z/)
    manifest.tag_object.should match(/\A[0-9a-f]{40}\z/)
    manifest.tarball_sha256.should match(/\A[0-9a-f]{64}\z/)
    manifest.namespace.should eq "Crystal::Beryl"
  end

  it "matches the sha256 of every pinned file" do
    list_of_mismatches = manifest.list_of_files.reject do |file|
      target = File.join(VENDOR_DIRECTORY, file.path)
      File.file?(target) && Digest::SHA256.hexdigest(File.read(target)) == file.sha256
    end
    list_of_mismatches.map(&.path).should eq [] of String
  end

  it "holds no file without a pin" do
    list_of_pinned_paths = manifest.list_of_files.map(&.path)
    list_of_present_paths = Dir.glob(File.join(VENDOR_DIRECTORY, "**", "*"), match: :dot_files)
      .select { |path| File.file?(path) }
      .map { |path| Path[path].relative_to(VENDOR_DIRECTORY).to_posix.to_s }
      .reject { |path| path == "BERYL_VENDORED.json" }
    (list_of_present_paths - list_of_pinned_paths).should eq [] of String
  end
end
