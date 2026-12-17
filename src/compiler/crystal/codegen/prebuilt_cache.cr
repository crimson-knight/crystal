require "io/sized"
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
  # The caller supplies the trusted SHA-256 of the canonical manifest independently.
  # The manifest pins the compiler version, commit, binary, LLVM version, flags,
  # target triple, and `shard.lock` SHA-256, and pins every payload file by
  # SHA-256. Any mismatch or parse/IO error fails closed before touching the
  # recipient cache directory, so the caller rebuilds cleanly from source.
  class PrebuiltCache
    # Reports an unusable bundle. The build falls back to local compilation.
    class Refusal < Exception
    end

    # Describes the exact compiler and project that can consume these objects.
    struct Key
      include JSON::Serializable
      include JSON::Serializable::Strict

      getter compiler_version : String
      getter compiler_sha256 : String
      getter flags_sha256 : String
      getter target_triple : String
      getter shard_lock_sha256 : String
      getter compiler_commit : String
      getter llvm_version : String

      def initialize(
        @compiler_version : String,
        @compiler_sha256 : String,
        @flags_sha256 : String,
        @target_triple : String,
        @shard_lock_sha256 : String,
        @compiler_commit : String,
        @llvm_version : String,
      )
      end

      # Raises Refusal at the first incompatible setting.
      def verify(expected : Key) : Nil
        raise Refusal.new("compiler version mismatch") unless compiler_version == expected.compiler_version
        raise Refusal.new("compiler commit mismatch") unless compiler_commit == expected.compiler_commit
        raise Refusal.new("LLVM version mismatch") unless llvm_version == expected.llvm_version
        raise Refusal.new("target triple mismatch") unless target_triple == expected.target_triple
        raise Refusal.new("compiler SHA256 mismatch") unless compiler_sha256 == expected.compiler_sha256
        raise Refusal.new("flags mismatch") unless flags_sha256 == expected.flags_sha256
        raise Refusal.new("shard.lock mismatch") unless shard_lock_sha256 == expected.shard_lock_sha256
      end
    end

    # Pins one flat payload filename to the SHA-256 of its bytes.
    struct Entry
      include JSON::Serializable
      include JSON::Serializable::Strict

      getter filename : String
      getter sha256 : String

      def initialize(@filename : String, @sha256 : String)
      end
    end

    # Records the ordered, complete set of payloads for one build mode.
    struct Manifest
      include JSON::Serializable
      include JSON::Serializable::Strict

      getter format_version : Int32
      getter mode : String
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

    FORMAT_VERSION        = 2
    MANIFEST              = "manifest.json"
    PORTABLE_PATHS_MARKER = "portable_paths"
    MAX_MANIFEST_BYTES    = 4_194_304
    # Two SHA-256 strings per partition, even before names and JSON syntax.
    MAX_PARTITION_COUNT     = MAX_MANIFEST_BYTES // 128
    MAX_FILE_BYTES          = 64 * 1024 * 1024
    MAX_BUNDLE_BYTES        = 512 * 1024 * 1024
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
      PrebuiltCache.check_partition_count(@partition_count) if @mode == MODE_RELEASE_PARTITIONS
    end

    # Bounds the count before the compiler allocates any per-partition data.
    def self.check_partition_count(count : Int32) : Nil
      raise Refusal.new("requires at least two release partitions") if count < 2
      raise Refusal.new("oversized manifest") if count > MAX_PARTITION_COUNT
    end

    # Resolves the existing parent of a future output through symlinks.
    private def self.resolve_path(path : String) : String
      # Resolve existing components first. Expanding "link/.." lexically
      # would discard the link before the filesystem can follow it.
      current = path
      suffix = [] of String
      until File.exists?(current, follow_symlinks: false)
        parent = File.dirname(current)
        raise Refusal.new("unresolvable path") if current == parent
        suffix << File.basename(current)
        current = parent
      end
      resolved = File.realpath(current)
      suffix.reverse_each { |part| resolved = File.join(resolved, part) }
      File.expand_path(resolved)
    end

    protected def self.inside?(path : String, root : String) : Bool
      path == root || path.starts_with?(root.ends_with?('/') ? root : "#{root}/")
    end

    # The linker expands its output name. Companion cleanup and dsymutil
    # also use the original spelling, including any symlink before "..".
    private def self.each_output(output : String, & : String, String ->) : Nil
      [output, File.expand_path(output)].uniq.each do |path|
        yield path, "the build output"
        {% if flag?(:darwin) %}
          yield "#{path}.dwarf", "a DWARF companion"
          yield "#{path}.dwarf.tmp", "a DWARF companion"
        {% end %}
      end
    end

    # A file operation can replace a symlink itself or follow its target.
    private def self.overlaps_output?(path : String, root : String) : Bool
      inside?(resolve_path(path), root) || inside?(resolve_path(File.dirname(path)), root)
    end

    # Checks writable locations before the cache manager creates a directory
    # or prunes old caches. A normal fallback would write there too.
    def self.check_read_only_root(source : String, local : String?, output : String, export : String?) : Nil
      return unless Dir.exists?(source)
      root = File.realpath(source)
      if local
        destination = resolve_path(File.expand_path(local))
        if inside?(destination, root) || inside?(root, destination)
          raise Refusal.new("prebuilt cache overlaps a writable build path")
        end
      end
      each_output(output) do |path, _|
        raise Refusal.new("prebuilt cache overlaps a writable build path") if overlaps_output?(path, root)
      end
      if export && overlaps_output?(export, root)
        raise Refusal.new("prebuilt cache overlaps a writable build path")
      end
    end

    # Keeps an export outside the cache tree that CacheDir can prune.
    def self.check_export_root(destination : String, local : String) : Nil
      target = resolve_path(destination)
      cache = resolve_path(File.expand_path(local))
      if inside?(target, cache) || inside?(cache, target)
        raise Refusal.new("export destination overlaps the writable cache")
      end
    end

    # Checks an export destination before the build starts, so a bad path
    # costs no compilation and leaves no new executable behind. The
    # destination must be a nonempty path that does not exist yet, under an
    # existing directory, apart from the executable the build writes.
    def self.check_export_destination(destination : String, output : String) : Nil
      raise Refusal.new("empty destination") if destination.empty?
      raise Refusal.new("destination already exists") if File.exists?(destination, follow_symlinks: false)
      parent = File.dirname(destination)
      raise Refusal.new("destination parent is not a directory: #{parent}") unless Dir.exists?(parent)
      target = resolve_path(destination)
      each_output(output) do |path, description|
        reserved = resolve_path(path)
        collision = target == reserved
        {% if flag?(:darwin) || flag?(:win32) %}
          # Future siblings may be aliases on a case-insensitive volume.
          collision ||= target.downcase == reserved.downcase
        {% end %}
        raise Refusal.new("destination is #{description}") if collision
      end
    end

    # Hashes one regular file, rejecting symlinks and replacements.
    def self.sha256(path : String) : String
      with_file(path) { |file, _| Crystal::Digest::SHA256.hexdigest(file) }
    end

    # Compare the opened descriptor with the original directory entry. Bound
    # reads separately, since a file can grow without changing its identity.
    protected def self.with_file(path : String, &)
      original = File.info(path, follow_symlinks: false)
      raise Refusal.new("expected a regular file: #{path}") unless original.file?
      File.open(path, "rb") do |file|
        raise Refusal.new("file replaced: #{path}") unless original.same_file?(file.info)
        result = yield file, original.size
        current = File.info(path, follow_symlinks: false)
        unless original.same_file?(current) && original.size == current.size && original.modification_time == current.modification_time
          raise Refusal.new("file changed: #{path}")
        end
        result
      end
    end

    # Normalizes paths inside the compiler's own installation folder so that a
    # prebuilt cache exported on one machine matches the identical compiler
    # binary poured into another prefix, while still hashing user path entries.
    def self.normalize_toolchain_env_value(raw_value : String?, toolchain_root : String?) : String?
      return raw_value unless raw_value && toolchain_root && !toolchain_root.empty?

      raw_value.split(Process::PATH_DELIMITER).map do |segment|
        # A relative entry belongs to the app, even for a project inside
        # the compiler checkout. Only normalize absolute install paths.
        next segment unless segment.starts_with?('/')
        expanded = File.expand_path(segment)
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

    # Rejects empty payloads and sizes above either remaining allowance.
    def self.check_size(filename : String, size : Int64, available : Int64) : Nil
      raise Refusal.new("empty file: #{filename}") if size <= 0
      raise Refusal.new("oversized file: #{filename}") if size > MAX_FILE_BYTES
      raise Refusal.new("oversized bundle") if size > available
    end

    private def copy_payload(source : String, staging : String, filename : String, available : Int64) : Int64
      PrebuiltCache.with_file(File.join(source, filename)) do |file, size|
        PrebuiltCache.check_size(filename, size, available)
        output = File.join(staging, filename)
        raise Refusal.new("duplicate cache filename") if File.exists?(output, follow_symlinks: false)
        File.open(output, "wb") do |copy|
          unless IO.copy(file, copy, size) == size && file.read_byte.nil?
            raise Refusal.new("file changed: #{filename}")
          end
        end
        size
      end
    end

    private def valid_flat_filename?(filename : String) : Bool
      return false if filename.bytesize > 255 || filename.empty? || filename == "." || filename == ".." || filename == MANIFEST
      !filename.includes?('/') && !filename.includes?('\\') && !filename.includes?('\0')
    end

    # Atomic directory swap: populates a private `0o700` staging sibling and
    # renames it onto *destination* only after every check succeeds. Registers
    # active staging directories with `SignalCleanup` so an interrupted import
    # or export leaves no partial directory behind.
    @@list_of_staging_directories = [] of String
    @@staging_lock = Sync::Mutex.new
    @@cleanup_handlers_installed = false

    # Removes active staging directories on interruption or process exit.
    def self.cleanup_staging_directories : Nil
      list_of_directories = @@staging_lock.synchronize do
        copied = @@list_of_staging_directories.dup
        @@list_of_staging_directories.clear
        copied
      end
      list_of_directories.each { |directory| FileUtils.rm_rf(directory) if Dir.exists?(directory) }
    end

    # Transfers cleanup of a private staging directory to the signal handler
    # until publication or rollback releases it.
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

    # :nodoc:
    def self.unregister_staging_directory(directory : String) : Nil
      @@staging_lock.synchronize { @@list_of_staging_directories.delete(directory) }
    end

    private def publish(destination : String, replacing : File::Info? = nil, & : String ->) : Nil
      staging = File.join(File.dirname(destination), ".prebuilt-#{Random::Secure.hex(16)}")
      Dir.mkdir(staging, 0o700)
      PrebuiltCache.register_staging_directory(staging)
      begin
        yield staging
        if replacing
          current = File.info(destination, follow_symlinks: false)
          raise Refusal.new("local cache changed") unless replacing.same_file?(current) && Dir.empty?(destination)
        elsif File.exists?(destination, follow_symlinks: false)
          raise Refusal.new("destination already exists")
        end
        File.rename(staging, destination)
      ensure
        PrebuiltCache.unregister_staging_directory(staging)
        FileUtils.rm_rf(staging) if Dir.exists?(staging)
      end
    end

    # Publishes the completed build to a new directory under an existing
    # parent. The caller holds compiler.lock and supplies the linked roster.
    # Returns the manifest digest computed before publication. Raises Refusal
    # for stale, incomplete or oversized input.
    def export(source : String, destination : String, list_of_object_names : Array(String) = [] of String,
               *, include_numbering : Bool = true, ir_skip_salt : String? = nil) : String
      raise Refusal.new("destination already exists") if File.exists?(destination, follow_symlinks: false)
      bc_flags_path = File.join(source, @bc_flags_basename)
      PrebuiltCache.with_file(bc_flags_path) do |file, size|
        raise Refusal.new("local flags mismatch") unless size == @bc_flags.bytesize && IO::Sized.new(file, size).gets_to_end == @bc_flags
      end

      filenames = case @mode
                  when MODE_RELEASE_PARTITIONS
                    list = list_of_partition_pair_filenames
                    if include_numbering && File.file?(File.join(source, StableNumbering::FILENAME))
                      list << StableNumbering::FILENAME
                    end
                    list
                  when MODE_MULTI_MODULE
                    export_filenames_for_multi_module(list_of_object_names)
                  else
                    raise Refusal.new("unsupported prebuilt cache mode: #{@mode}")
                  end
      _, stems = validate_manifest_roster(filenames)

      digest = ""
      publish(destination) do |staging|
        available = MAX_BUNDLE_BYTES.to_i64
        list_of_entries = filenames.map do |filename|
          available -= copy_payload(source, staging, filename, available)
          Entry.new(filename, PrebuiltCache.sha256(File.join(staging, filename)))
        end
        encoded = Manifest.new(FORMAT_VERSION, @mode, @key, list_of_entries).to_json
        raise Refusal.new("oversized manifest") if encoded.bytesize > MAX_MANIFEST_BYTES
        verify_staged_files(staging, filenames, stems, source, ir_skip_salt)
        digest = Crystal::Digest::SHA256.hexdigest(encoded)
        File.write(File.join(staging, MANIFEST), encoded)
      end
      digest
    end

    # Seeds an existing empty directory from read-only *source*. Checks the
    # independent *pin* before decoding and hashes private copies before use.
    # Returns the number of candidates. Refusal, IO and JSON errors leave
    # the destination untouched.
    def seed(source : String, destination : String, pin : String?) : Int32
      unless pin && pin.matches?(/\A[0-9a-f]{64}\z/)
        raise Refusal.new("expected a trusted manifest SHA256")
      end
      recipient = File.info(destination, follow_symlinks: false)
      raise Refusal.new("invalid local cache") unless recipient.directory?
      raise Refusal.new("local cache already populated") unless Dir.empty?(destination)
      raise Refusal.new("invalid cache directory") unless File.info(source, follow_symlinks: false).directory?
      if PrebuiltCache.inside?(File.realpath(destination), File.realpath(source))
        raise Refusal.new("overlapping cache directories")
      end

      encoded = PrebuiltCache.with_file(File.join(source, MANIFEST)) do |file, size|
        raise Refusal.new("empty manifest") if size == 0
        raise Refusal.new("oversized manifest") if size > MAX_MANIFEST_BYTES
        IO::Sized.new(file, MAX_MANIFEST_BYTES + 1).gets_to_end
      end
      raise Refusal.new("oversized manifest") if encoded.bytesize > MAX_MANIFEST_BYTES
      raise Refusal.new("manifest SHA256 mismatch") unless Crystal::Digest::SHA256.hexdigest(encoded) == pin
      raise Refusal.new("invalid manifest encoding") unless encoded.valid_encoding?
      manifest = Manifest.from_json(encoded)
      raise Refusal.new("noncanonical manifest") unless manifest.to_json == encoded
      raise Refusal.new("format version mismatch") unless manifest.format_version == FORMAT_VERSION
      raise Refusal.new("cache mode mismatch") unless manifest.mode == @mode
      manifest.key.verify(@key)

      filenames = manifest.list_of_files.map(&.filename)
      seeded_unit_count, stems = validate_manifest_roster(filenames)
      remaining = filenames.to_set
      remaining << MANIFEST
      Dir.each_child(source) do |child|
        raise Refusal.new("cache roster mismatch") unless remaining.delete(child)
      end
      raise Refusal.new("cache roster mismatch") unless remaining.empty?

      publish(destination, recipient) do |staging|
        available = MAX_BUNDLE_BYTES.to_i64
        manifest.list_of_files.each do |entry|
          available -= copy_payload(source, staging, entry.filename, available)
          unless PrebuiltCache.sha256(File.join(staging, entry.filename)) == entry.sha256
            raise Refusal.new("SHA256 mismatch for #{entry.filename}")
          end
        end
        verify_staged_files(staging, filenames, stems)
        File.write(File.join(staging, @bc_flags_basename), @bc_flags)
        File.write(File.join(staging, PORTABLE_PATHS_MARKER), "1\n")
      end

      seeded_unit_count
    end

    private def export_filenames_for_multi_module(list_of_object_names : Array(String)) : Array(String)
      raise Refusal.new("no cached object modules to export") if list_of_object_names.empty?
      filenames = [StableNumbering::FILENAME, IrSkip::FILENAME]
      list_of_object_names.sort.each do |object_name|
        stem = object_name.rchop?(@object_extension)
        raise Refusal.new("module roster mismatch") unless stem
        filenames << object_name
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

    private def verify_staged_files(
      staging : String,
      list_of_filenames : Array(String),
      list_of_stems : Array(String),
      exporting_from : String? = nil,
      ir_skip_salt : String? = nil,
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
          raise Refusal.new("empty partition hash for #{stem}") if record.bitcode_hash.empty?
          if exporting_from
            unless record.describes?(record.bitcode_hash, File.join(exporting_from, File.basename(object_path)))
              raise Refusal.new("missing or stale partition #{stem}")
            end
            next
          end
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
        unless IrSkip::Manifest.load?(staging, ir_skip_salt)
          raise Refusal.new("invalid ir_skip_manifest.bin")
        end

        list_of_stems.each do |stem|
          record_path = File.join(staging, "#{stem}#{CachedObjectRecord::FILE_EXTENSION}")
          object_path = File.join(staging, "#{stem}#{@object_extension}")
          record = CachedObjectRecord.from_json(File.read(record_path))
          raise Refusal.new("empty module hash for #{stem}") if record.module_hash.empty?
          if exporting_from
            unless record.describes_objects?([File.join(exporting_from, File.basename(object_path))])
              raise Refusal.new("missing or stale cached object #{stem}")
            end
            next
          end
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
