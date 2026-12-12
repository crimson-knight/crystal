require "crystal/digest/sha256"
require "file_utils"
require "sync/mutex"
require "../signal_cleanup"
require "./cached_object_record"
require "./ir_skip"
require "./partition_object_record"
require "./stable_numbering"

module Crystal
  class Program
    # Whether debug file metadata and `IrSkip` line keys normalize project and
    # standard-library prefixes so cached objects match across directories and
    # install roots. Off unless `--prebuilt-cache`, `--export-prebuilt-cache`,
    # or a cache directory already seeded by one is active.
    property? portable_cache_paths : Bool = false
    property portable_project_root : String? = nil
    property portable_stdlib_root : String? = nil

    # Maps *filename* to a directory-independent relative path when
    # `#portable_cache_paths?` is enabled, preserving `File.dirname` + `/` +
    # `File.basename` round-tripping for `LinePatch` DWARF tables.
    def portable_source_path(filename : String) : String
      return filename unless @portable_cache_paths

      if project_root = @portable_project_root
        if relative = filename.lchop?("#{project_root}/")
          return relative.includes?('/') ? relative : "./#{relative}"
        end
      end

      if stdlib_root = @portable_stdlib_root
        if relative = filename.lchop?("#{stdlib_root}/")
          return "$STDLIB/#{relative}"
        end
      end

      filename
    end
  end

  # Exports and seeds verified prebuilt scaffold caches (`--prebuilt-cache DIR`
  # / `CRYSTAL_PREBUILT_CACHE` and `--export-prebuilt-cache DIR`).
  #
  # Supports two build modes:
  # - `"release_partitions"`: native single-module `-O3` release partitions
  #   (`_main.o3.p<i...>of<n>.{o,partition}` plus optional `stable_numbering.json`).
  # - `"multi_module"`: per-type incremental object modules (`<unit>.{o,hash}`,
  #   `stable_numbering.json`, and `ir_skip_manifest.bin`, omitting `.bc` files).
  #
  # Every cache bundle is treated as a pinned dependency: its manifest pins the
  # compiler version, compiler executable SHA-256, build-shape flags SHA-256,
  # target triple, and `shard.lock` SHA-256, and pins every payload file by
  # SHA-256. Any mismatch or parse/IO error fails closed before touching the
  # recipient cache directory, so the caller rebuilds cleanly from source.
  class PrebuiltCache
    class Refusal < Exception
    end

    struct Key
      include JSON::Serializable
      include JSON::Serializable::Strict

      getter compiler_version : String
      getter compiler_sha256 : String
      getter flags_sha256 : String
      getter target_triple : String
      getter shard_lock_sha256 : String

      def initialize(
        @compiler_version : String,
        @compiler_sha256 : String,
        @flags_sha256 : String,
        @target_triple : String,
        @shard_lock_sha256 : String,
      )
      end

      def verify(expected : Key) : Nil
        raise Refusal.new("compiler version mismatch") unless compiler_version == expected.compiler_version
        raise Refusal.new("compiler SHA256 mismatch") unless compiler_sha256 == expected.compiler_sha256
        raise Refusal.new("flags mismatch") unless flags_sha256 == expected.flags_sha256
        raise Refusal.new("target triple mismatch") unless target_triple == expected.target_triple
        raise Refusal.new("shard.lock mismatch") unless shard_lock_sha256 == expected.shard_lock_sha256
      end
    end

    struct Entry
      include JSON::Serializable
      include JSON::Serializable::Strict

      getter filename : String
      getter sha256 : String

      def initialize(@filename : String, @sha256 : String)
      end
    end

    struct Manifest
      include JSON::Serializable
      include JSON::Serializable::Strict

      getter format_version : Int32
      getter mode : String = MODE_RELEASE_PARTITIONS
      getter key : Key
      getter list_of_files : Array(Entry)

      def initialize(
        @format_version : Int32,
        @mode : String,
        @key : Key,
        @list_of_files : Array(Entry),
      )
      end
    end

    FORMAT_VERSION          = 1
    MANIFEST                = "manifest.json"
    PORTABLE_PATHS_MARKER   = "portable_paths"
    MAX_MANIFEST_BYTES      = 4_194_304
    MODE_RELEASE_PARTITIONS = "release_partitions"
    MODE_MULTI_MODULE       = "multi_module"

    getter mode : String
    getter key : Key
    getter partition_count : Int32
    getter bc_flags : String
    getter bc_flags_basename : String
    getter object_extension : String

    def initialize(
      @key : Key,
      @partition_count : Int32,
      @bc_flags : String,
      @mode : String = MODE_RELEASE_PARTITIONS,
      @bc_flags_basename : String = "bc_flags.o3",
      @object_extension : String = ".o",
    )
    end

    def self.sha256(path : String) : String
      info = File.info(path, follow_symlinks: false)
      raise Refusal.new("expected a regular file: #{path}") unless info.file?
      File.open(path, "rb") { |file| Crystal::Digest::SHA256.hexdigest(file) }
    end

    # Normalizes paths inside the compiler's own installation folder so that a
    # prebuilt cache exported on one machine matches the identical compiler
    # binary poured into another prefix, while still hashing user path entries.
    def self.normalize_toolchain_env_value(raw_value : String?, toolchain_root : String?) : String?
      return raw_value unless raw_value && toolchain_root && !toolchain_root.empty?

      raw_value.split(Process::PATH_DELIMITER).map do |segment|
        expanded = segment.empty? ? segment : File.expand_path(segment)
        if expanded == toolchain_root
          "$TOOLCHAIN"
        elsif relative = expanded.lchop?("#{toolchain_root}/")
          "$TOOLCHAIN/#{relative}"
        else
          segment
        end
      end.join(Process::PATH_DELIMITER)
    end

    private def list_of_partition_stems : Array(String)
      Array.new(@partition_count) { |index| "_main.o3.p#{index}of#{@partition_count}" }
    end

    private def list_of_partition_pair_filenames : Array(String)
      list_of_partition_stems.flat_map { |stem| ["#{stem}#{@object_extension}", "#{stem}#{PartitionObjectRecord::FILE_EXTENSION}"] }
    end

    private def regular_file(path : String) : File::Info
      metadata = File.info(path, follow_symlinks: false)
      raise Refusal.new("expected a regular file: #{path}") unless metadata.file? && metadata.size > 0
      metadata
    end

    private def valid_flat_filename?(filename : String) : Bool
      return false if filename.empty? || filename == "." || filename == ".." || filename == MANIFEST
      !filename.includes?('/') && !filename.includes?('\\') && !filename.includes?('\0')
    end

    # Atomic directory swap: populates a private `0o700` staging sibling and
    # renames it onto *destination* only after every check succeeds. Registers
    # active staging directories with `SignalCleanup` so an interrupted import
    # or export leaves no partial directory behind.
    @@list_of_staging_directories = [] of String
    @@staging_lock = Sync::Mutex.new
    @@cleanup_handlers_installed = false

    def self.cleanup_staging_directories : Nil
      list_of_directories = @@staging_lock.synchronize do
        @@list_of_staging_directories.dup.tap(&.clear)
      end
      list_of_directories.each { |directory| FileUtils.rm_rf(directory) if Dir.exists?(directory) }
    end

    def self.register_staging_directory(directory : String) : Nil
      @@staging_lock.synchronize do
        unless @@cleanup_handlers_installed
          @@cleanup_handlers_installed = true
          at_exit { cleanup_staging_directories }
          SignalCleanup.register { cleanup_staging_directories }
        end
        @@list_of_staging_directories << directory
      end
    end

    def self.unregister_staging_directory(directory : String) : Nil
      @@staging_lock.synchronize { @@list_of_staging_directories.delete(directory) }
    end

    private def publish(destination : String, & : String ->) : Nil
      staging = File.join(File.dirname(destination), ".prebuilt-#{Random::Secure.hex(16)}")
      PrebuiltCache.register_staging_directory(staging)
      begin
        Dir.mkdir(staging, 0o700)
        yield staging
        File.rename(staging, destination)
      ensure
        PrebuiltCache.unregister_staging_directory(staging)
        FileUtils.rm_rf(staging) if Dir.exists?(staging)
      end
    end

    def export(source : String, destination : String) : Nil
      raise Refusal.new("destination already exists") if File.exists?(destination, follow_symlinks: false)
      bc_flags_path = File.join(source, @bc_flags_basename)
      raise Refusal.new("local flags mismatch") unless File.file?(bc_flags_path) && File.read(bc_flags_path).strip == @bc_flags.strip

      list_of_export_filenames =
        case @mode
        when MODE_RELEASE_PARTITIONS
          export_filenames_for_release_partitions(source)
        when MODE_MULTI_MODULE
          export_filenames_for_multi_module(source)
        else
          raise Refusal.new("unsupported prebuilt cache mode: #{@mode}")
        end

      publish(destination) do |staging|
        list_of_entries = list_of_export_filenames.map do |filename|
          source_path = File.join(source, filename)
          regular_file(source_path)
          copied_path = File.join(staging, filename)
          File.copy(source_path, copied_path)
          Entry.new(filename, PrebuiltCache.sha256(copied_path))
        end
        manifest = Manifest.new(FORMAT_VERSION, @mode, @key, list_of_entries)
        File.write(File.join(staging, MANIFEST), manifest.to_json)
      end
    end

    def seed(source : String, destination : String) : Int32
      raise Refusal.new("local cache already populated") unless Dir.empty?(destination)
      raise Refusal.new("invalid cache directory") unless File.info(source, follow_symlinks: false).directory?

      manifest_path = File.join(source, MANIFEST)
      raise Refusal.new("oversized manifest") if regular_file(manifest_path).size > MAX_MANIFEST_BYTES
      encoded = File.read(manifest_path)
      manifest = Manifest.from_json(encoded)
      # Canonical round-trip excludes duplicate JSON members and trailing bytes.
      raise Refusal.new("noncanonical manifest") unless manifest.to_json == encoded
      raise Refusal.new("format version mismatch") unless manifest.format_version == FORMAT_VERSION
      raise Refusal.new("cache mode mismatch") unless manifest.mode == @mode
      manifest.key.verify(@key)

      list_of_manifest_filenames = manifest.list_of_files.map(&.filename)
      unless Dir.children(source).sort == (list_of_manifest_filenames + [MANIFEST]).sort
        raise Refusal.new("cache roster mismatch")
      end
      seeded_unit_count, list_of_unit_stems = validate_manifest_roster(list_of_manifest_filenames)

      publish(destination) do |staging|
        manifest.list_of_files.each do |entry|
          original = File.join(source, entry.filename)
          regular_file(original)
          copied = File.join(staging, entry.filename)
          File.copy(original, copied)
          unless PrebuiltCache.sha256(copied) == entry.sha256
            raise Refusal.new("SHA256 mismatch for #{entry.filename}")
          end
        end

        # Only after every file in the private staging directory has passed its
        # SHA-256 check do we parse records and rebind local object stamps.
        verify_and_rebind_staged_files(staging, list_of_manifest_filenames, list_of_unit_stems)
        File.write(File.join(staging, @bc_flags_basename), @bc_flags)
        File.write(File.join(staging, PORTABLE_PATHS_MARKER), "1\n")
      end

      seeded_unit_count
    end

    private def export_filenames_for_release_partitions(source : String) : Array(String)
      list_of_partition_stems.each do |stem|
        record_path = File.join(source, "#{stem}#{PartitionObjectRecord::FILE_EXTENSION}")
        object_path = File.join(source, "#{stem}#{@object_extension}")
        record = PartitionObjectRecord.read?(record_path)
        unless record && record.describes?(record.bitcode_hash, object_path)
          raise Refusal.new("missing or stale partition #{stem}")
        end
      end
      filenames = list_of_partition_pair_filenames
      stable_path = File.join(source, StableNumbering::FILENAME)
      if File.file?(stable_path) && File.size(stable_path) > 0
        filenames << StableNumbering::FILENAME
      end
      filenames
    end

    private def export_filenames_for_multi_module(source : String) : Array(String)
      stable_path = File.join(source, StableNumbering::FILENAME)
      ir_skip_path = File.join(source, IrSkip::FILENAME)
      regular_file(stable_path)
      regular_file(ir_skip_path)

      list_of_stems = [] of String
      Dir.each_child(source) do |child|
        next unless stem = child.rchop?(CachedObjectRecord::FILE_EXTENSION)
        next if stem.empty?
        record_path = File.join(source, child)
        object_name = "#{stem}#{@object_extension}"
        object_path = File.join(source, object_name)
        next unless File.file?(object_path)
        record = CachedObjectRecord.read?(record_path)
        unless record && record.describes_objects?([object_path])
          raise Refusal.new("missing or stale cached object #{stem}")
        end
        list_of_stems << stem
      end
      raise Refusal.new("no cached object modules to export") if list_of_stems.empty?
      list_of_stems.sort!

      filenames = [StableNumbering::FILENAME, IrSkip::FILENAME]
      list_of_stems.each do |stem|
        filenames << "#{stem}#{@object_extension}"
        filenames << "#{stem}#{CachedObjectRecord::FILE_EXTENSION}"
      end
      filenames
    end

    private def validate_manifest_roster(list_of_filenames : Array(String)) : {Int32, Array(String)}
      unless list_of_filenames.all? { |name| valid_flat_filename?(name) } && list_of_filenames.uniq.size == list_of_filenames.size
        raise Refusal.new("cache roster mismatch")
      end

      case @mode
      when MODE_RELEASE_PARTITIONS
        expected_pairs = list_of_partition_pair_filenames
        valid = (list_of_filenames == expected_pairs) ||
                (list_of_filenames == expected_pairs + [StableNumbering::FILENAME])
        raise Refusal.new("partition roster mismatch") unless valid
        {@partition_count, list_of_partition_stems}
      when MODE_MULTI_MODULE
        unless list_of_filenames.size >= 4 &&
               list_of_filenames[0] == StableNumbering::FILENAME &&
               list_of_filenames[1] == IrSkip::FILENAME &&
               list_of_filenames.size.even?
          raise Refusal.new("module roster mismatch")
        end
        list_of_stems = [] of String
        index = 2
        while index < list_of_filenames.size
          object_file = list_of_filenames[index]
          hash_file = list_of_filenames[index + 1]
          stem = object_file.rchop?(@object_extension)
          unless stem && !stem.empty? && hash_file == "#{stem}#{CachedObjectRecord::FILE_EXTENSION}"
            raise Refusal.new("module roster mismatch")
          end
          list_of_stems << stem
          index += 2
        end
        raise Refusal.new("module roster mismatch") unless list_of_stems == list_of_stems.sort
        {list_of_stems.size, list_of_stems}
      else
        raise Refusal.new("unsupported prebuilt cache mode: #{@mode}")
      end
    end

    private def verify_and_rebind_staged_files(
      staging : String,
      list_of_filenames : Array(String),
      list_of_stems : Array(String),
    ) : Nil
      if list_of_filenames.includes?(StableNumbering::FILENAME)
        StableNumbering.from_json(File.read(File.join(staging, StableNumbering::FILENAME)))
      end

      case @mode
      when MODE_RELEASE_PARTITIONS
        list_of_stems.each do |stem|
          record_path = File.join(staging, "#{stem}#{PartitionObjectRecord::FILE_EXTENSION}")
          object_path = File.join(staging, "#{stem}#{@object_extension}")
          record = PartitionObjectRecord.from_json(File.read(record_path))
          unless record.object_stamp.byte_size == File.size(object_path)
            raise Refusal.new("object size mismatch for #{stem}")
          end
          PartitionObjectRecord.write(
            record_path,
            record.bitcode_hash,
            record.list_of_referenced_names,
            record.list_of_exports,
            object_path
          )
        end
      when MODE_MULTI_MODULE
        ir_skip_path = File.join(staging, IrSkip::FILENAME)
        magic_slice = Bytes.new(IrSkip::MAGIC.bytesize)
        has_magic = File.open(ir_skip_path, "rb") { |file| file.read_fully?(magic_slice) != nil }
        unless has_magic && String.new(magic_slice) == IrSkip::MAGIC
          raise Refusal.new("invalid ir_skip_manifest.bin magic")
        end

        list_of_stems.each do |stem|
          record_path = File.join(staging, "#{stem}#{CachedObjectRecord::FILE_EXTENSION}")
          object_path = File.join(staging, "#{stem}#{@object_extension}")
          record = CachedObjectRecord.from_json(File.read(record_path))
          unless record.list_of_object_stamps.size == 1 && record.list_of_object_stamps[0].byte_size == File.size(object_path)
            raise Refusal.new("object size mismatch for #{stem}")
          end
          new_stamp = CachedObjectRecord::FileStamp.of?(object_path) || raise Refusal.new("missing staged object #{stem}")
          rebound = CachedObjectRecord.new(record.module_hash, [new_stamp])
          File.write(record_path, rebound.to_json)
        end
      end
    end
  end
end
