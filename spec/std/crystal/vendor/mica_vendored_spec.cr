require "../../spec_helper"
require "json"
require "digest/sha256"
require "crystal/mica/version"

# The offline half of `scripts/vendor_crystal_mica.cr --check`: every file of
# the vendored Mica matches the sha256 its manifest pins, and no file under
# `src/crystal/mica/` is there without a pin (the manifest itself is the one
# exemption). Change Mica in its own repository, tag a release and vendor it
# again; an edit made here fails this spec.
private struct VendoredMicaFile
  include JSON::Serializable

  getter path : String = ""
  getter sha256 : String = ""
end

private struct VendoredMicaManifest
  include JSON::Serializable

  getter source : String = ""
  getter tag : String = ""
  getter version : String = ""
  getter commit : String = ""
  getter tree : String = ""
  getter tag_object : String = ""
  getter tarball_sha256 : String = ""
  getter namespace : String = ""
  getter list_of_files : Array(VendoredMicaFile) = [] of VendoredMicaFile
end

private MICA_DIRECTORY = File.expand_path("../../../../src/crystal/mica", __DIR__)

describe "the vendored Mica" do
  manifest = VendoredMicaManifest.from_json(File.read(File.join(MICA_DIRECTORY, "VENDORED.json")))

  it "pins one tagged Mica release under the Crystal namespace" do
    manifest.source.should eq "https://github.com/amberframework/mica"
    manifest.tag.should match(/\Av\d+\.\d+\.\d+\z/)
    manifest.tag.should eq "v#{manifest.version}"
    manifest.commit.should match(/\A[0-9a-f]{40}\z/)
    manifest.tree.should match(/\A[0-9a-f]{40}\z/)
    manifest.tag_object.should match(/\A[0-9a-f]{40}\z/)
    manifest.tarball_sha256.should match(/\A[0-9a-f]{64}\z/)
    manifest.namespace.should eq "Crystal::Mica"
  end

  it "names the same release in Crystal::Mica" do
    Crystal::Mica::VERSION.should eq manifest.version
    Crystal::Mica::TAG.should eq manifest.tag
    Crystal::Mica::COMMIT.should eq manifest.commit
  end

  it "matches the sha256 of every pinned file" do
    list_of_mismatches = manifest.list_of_files.reject do |file|
      target = File.join(MICA_DIRECTORY, file.path)
      File.file?(target) && Digest::SHA256.hexdigest(File.read(target)) == file.sha256
    end
    list_of_mismatches.map(&.path).should eq [] of String
  end

  it "holds no file without a pin" do
    list_of_pinned_paths = manifest.list_of_files.map(&.path)
    list_of_present_paths = Dir.glob(File.join(MICA_DIRECTORY, "**", "*"), match: :dot_files)
      .select { |path| File.file?(path) }
      .map { |path| Path[path].relative_to(MICA_DIRECTORY).to_posix.to_s }
      .reject { |path| path == "VENDORED.json" }
    (list_of_present_paths - list_of_pinned_paths).should eq [] of String
  end
end
