require "../../spec_helper"
require "json"
require "yaml"
require "digest/sha256"

# The compiler builds from the shards committed in lib/, and those copies
# carry changes of this repository (see each manifest's note), so shard.lock's
# checksums, which cover the upstream trees, do not verify them. The manifests
# in etc/vendored_lib do: every file of every copy matches the sha256 its
# manifest pins, no file is there without a pin, and each manifest pins the
# commit shard.lock pins. Change a copy by committing the change and running
# scripts/vendored_lib_manifest.rb; an edit made only here fails this spec.
private struct VendoredLibFile
  include JSON::Serializable

  getter path : String = ""
  getter sha256 : String? = nil
  getter source_sha256 : String? = nil
  getter symlink_target : String? = nil
end

private struct VendoredLibFork
  include JSON::Serializable

  getter commit : String = ""
  getter reason : String = ""
  getter list_of_paths : Array(String) = [] of String
end

private struct VendoredLibManifest
  include JSON::Serializable

  getter shard : String = ""
  getter source : String = ""
  getter commit : String = ""
  getter version : String = ""
  getter lock_checksum : String? = nil
  getter list_of_fork_changes : Array(VendoredLibFork) = [] of VendoredLibFork
  getter list_of_files : Array(VendoredLibFile) = [] of VendoredLibFile
end

private struct VendoredLibTopLevel
  include JSON::Serializable

  getter list_of_files : Array(VendoredLibFile) = [] of VendoredLibFile
end

private struct LockedShard
  include YAML::Serializable

  getter git : String = ""
  getter version : String = ""
  getter checksum : String? = nil
end

private struct ShardLock
  include YAML::Serializable

  getter shards : Hash(String, LockedShard) = {} of String => LockedShard
end

private ROOT_DIRECTORY     = File.expand_path("../../../..", __DIR__)
private LIB_DIRECTORY      = File.join(ROOT_DIRECTORY, "lib")
private MANIFEST_DIRECTORY = File.join(ROOT_DIRECTORY, "etc", "vendored_lib")
private TOP_LEVEL_MANIFEST = "top_level.json"

private def symlink?(path : String) : Bool
  file_info = File.info?(path, follow_symlinks: false)
  file_info ? file_info.symlink? : false
end

# Every file and symbolic link under *directory*, relative to it, without
# following links: shards adds a `lib -> ..` link inside each shard.
private def list_of_entries_under(directory : String, relative : String = "") : Array(String)
  list_of_entries = [] of String
  Dir.children(File.join(directory, relative)).each do |child|
    child_relative = relative.empty? ? child : "#{relative}/#{child}"
    absolute = File.join(directory, child_relative)
    if !symlink?(absolute) && File.directory?(absolute)
      list_of_entries.concat(list_of_entries_under(directory, child_relative))
    else
      list_of_entries << child_relative
    end
  end
  list_of_entries.sort
end

private def matches_pin?(directory : String, file : VendoredLibFile) : Bool
  absolute = File.join(directory, file.path)
  if target = file.symlink_target
    return File.readlink(absolute) == target if symlink?(absolute)
    {% if flag?(:win32) %}
      # A Windows checkout without symbolic links writes the target into a file.
      File.file?(absolute) && File.read(absolute) == target
    {% else %}
      false
    {% end %}
  elsif pinned_sha256 = file.sha256
    !symlink?(absolute) && File.file?(absolute) && Digest::SHA256.new.file(absolute).hexfinal == pinned_sha256
  else
    false
  end
end

private def list_of_shard_directories : Array(String)
  Dir.children(LIB_DIRECTORY).select do |child|
    absolute = File.join(LIB_DIRECTORY, child)
    !symlink?(absolute) && File.directory?(absolute)
  end.sort
end

describe "the shards vendored in lib/" do
  lock = ShardLock.from_yaml(File.read(File.join(ROOT_DIRECTORY, "shard.lock")))
  list_of_manifest_names = Dir.children(MANIFEST_DIRECTORY)
    .select(&.ends_with?(".json"))
    .reject(TOP_LEVEL_MANIFEST)
    .map(&.rchop(".json"))
    .sort

  it "has one manifest for each shard in lib/ and in shard.lock" do
    list_of_manifest_names.should eq list_of_shard_directories
    list_of_manifest_names.should eq lock.shards.keys.sort
  end

  it "pins only the files directly in lib/ that its top-level manifest lists" do
    top_level = VendoredLibTopLevel.from_json(File.read(File.join(MANIFEST_DIRECTORY, TOP_LEVEL_MANIFEST)))
    top_level.list_of_files.reject { |file| matches_pin?(LIB_DIRECTORY, file) }.map(&.path).should eq [] of String
    list_of_loose_entries = Dir.children(LIB_DIRECTORY).sort - list_of_shard_directories
    (list_of_loose_entries - top_level.list_of_files.map(&.path)).should eq [] of String
  end

  list_of_manifest_names.each do |name|
    describe name do
      manifest = VendoredLibManifest.from_json(File.read(File.join(MANIFEST_DIRECTORY, "#{name}.json")))
      copy_directory = File.join(LIB_DIRECTORY, name)

      it "pins the source, commit, version and checksum shard.lock pins" do
        locked = lock.shards[name]?
        locked.should_not be_nil
        if locked
          manifest.shard.should eq name
          manifest.source.should eq locked.git
          manifest.commit.should match(/\A[0-9a-f]{40}\z/)
          locked.version.should eq "#{manifest.version}+git.commit.#{manifest.commit}"
          manifest.lock_checksum.should eq locked.checksum
        end
      end

      it "gives every fork change a commit and a reason" do
        manifest.list_of_fork_changes.reject { |change| change.commit.matches?(/\A[0-9a-f]{40}\z/) && !change.reason.empty? }
          .map(&.commit).should eq [] of String
      end

      it "names a fork change for every file that differs from upstream" do
        list_of_changed_paths = manifest.list_of_fork_changes.flat_map(&.list_of_paths)
        manifest.list_of_files
          .select { |file| file.sha256 && file.sha256 != file.source_sha256 }
          .map(&.path)
          .reject { |path| list_of_changed_paths.includes?(path) }
          .should eq [] of String
      end

      it "matches the sha256 of every pinned file" do
        manifest.list_of_files.reject { |file| matches_pin?(copy_directory, file) }.map(&.path).should eq [] of String
      end

      it "holds no file without a pin" do
        (list_of_entries_under(copy_directory) - manifest.list_of_files.map(&.path)).should eq [] of String
      end
    end
  end
end
