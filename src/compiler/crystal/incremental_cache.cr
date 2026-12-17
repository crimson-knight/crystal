require "json"
require "llvm"
require "crystal/digest/sha256"
{% unless flag?(:without_mt) %}
  require "wait_group"
{% end %}
require "./syntax/ast"
require "./syntax/visitor"
require "./macro_program_inputs"

module Crystal
  # Structural signature of a type declaration (class, struct, module, enum, lib).
  # Captures the type's name, kind, parent type, and generic parameters.
  # Used for incremental compilation: if a type's signature hasn't changed,
  # dependent files may not need re-processing.
  record TypeDeclarationSig,
    name : String,
    kind : String,
    parent : String?,
    generic_params : Array(String) do
    include JSON::Serializable
  end

  # Structural signature of a method definition.
  # Captures the method name, argument names and type restrictions, return type
  # restriction, and whether it's abstract. Method body changes do NOT affect
  # this signature -- only the interface (arguments, types, abstract flag).
  record MethodSig,
    name : String,
    arg_names : Array(String),
    arg_restrictions : Array(String?),
    return_restriction : String?,
    is_abstract : Bool do
    include JSON::Serializable
  end

  # Aggregate top-level signature for a single source file.
  # Captures everything that TopLevelVisitor registers for this file:
  # type declarations, method signatures, include/extend (mixins),
  # constants, and whether the file contains top-level macro calls.
  #
  # If the FileTopLevelSignature for a changed file is identical to
  # the cached version, the change is "body-only" (method bodies changed
  # but no structural/interface change). Dependent files do not need
  # re-processing in that case.
  record FileTopLevelSignature,
    type_declarations : Array(TypeDeclarationSig),
    method_signatures : Array(MethodSig),
    mixins : Array(String),
    constants : Array(String),
    has_top_level_macro_calls : Bool do
    include JSON::Serializable
  end

  # Pre-allocation sizing hints captured after a compilation.
  # Stored in the incremental cache so that subsequent compilations can
  # pre-size hash tables and string pools, reducing rehash overhead.
  record AllocationHints,
    string_pool_capacity : UInt32 = 0_u32,
    unions_capacity : UInt32 = 0_u32,
    total_types_count : UInt32 = 0_u32,
    total_defs_count : UInt64 = 0_u64,
    module_count : UInt32 = 0_u32 do
    include JSON::Serializable

    # Returns the initial pool size with 25% headroom. Bound the count
    # before multiplying, even when an old cache supplies UInt32::MAX.
    def initial_string_pool_capacity : UInt32
      return 8_u32 if string_pool_capacity <= 8_u32
      string_pool_capacity.clamp(8_u32, 800_000_u32) * 5_u32 // 4_u32
    end
  end

  # Fingerprint of a single source file for incremental compilation tracking.
  # Includes mtime, content hash, and byte size for fast change detection.
  #
  # `mtime_epoch` is the modification time in Unix milliseconds: whole
  # seconds missed an edit that kept the size and came within the second of
  # the previous build (a build server reuse takes well under a second).
  record FileFingerprint,
    filename : String,
    mtime_epoch : Int64,
    content_hash : String,
    byte_size : UInt64 do
    include JSON::Serializable
  end

  # Serializable cache data written to disk between compilations.
  # Tracks compiler version, target, flags, and per-file fingerprints
  # so the cache can be invalidated when any of these change.
  # Also stores the module-to-file mapping from codegen so that unchanged
  # modules can skip LLVM IR generation entirely on the next build.
  class IncrementalCacheData
    include JSON::Serializable

    INPUT_FORMAT = "execution-evidence-v2"

    # Hash the original bytes read once, so another writer cannot attach
    # its own cache file to the observations this process decoded.
    @[JSON::Field(ignore: true)]
    property serialized_hash : String = ""

    getter input_format : String
    getter compiler_version : String
    getter codegen_target : String
    getter flags : Array(String)
    getter prelude : String
    getter file_fingerprints : Hash(String, FileFingerprint)

    # Roots in command-line order, including duplicates. Old records have
    # none and cannot match a build, which always has at least one root.
    getter list_of_source_roots : Array(String)
    getter list_of_root_hashes : Array(String)

    # Per-file top-level signatures extracted after the TopLevelVisitor pass.
    # Used by Phase 6 signature tracking to determine whether a changed file
    # has only body-level changes (signature identical) or structural changes
    # (signature differs). Nil when not available (old cache format or
    # incremental signatures not yet computed).
    @[JSON::Field(emit_null: false)]
    getter file_signatures : Hash(String, FileTopLevelSignature)? = nil

    # Pre-allocation sizing hints from the previous compilation.
    # Used to pre-size data structures (string pools, hash tables) on the
    # next build, reducing rehash overhead. Nil when not available (old
    # cache format or first compilation).
    @[JSON::Field(emit_null: false)]
    getter allocation_hints : AllocationHints? = nil

    # File-level dependency graph from the previous compilation.
    # Maps user_file => Array(provider_files): which files each file depends on
    # for method calls and type definitions. Used for smarter invalidation:
    # body-only changes in files with no dependents can be safely skipped.
    # Uses Array(String) instead of Set(String) for JSON serialization.
    # Nil when not available (old cache format or first compilation).
    @[JSON::Field(emit_null: false)]
    getter file_dependencies : Hash(String, Array(String))? = nil

    # A build with zero macro calls still supplies an explicit empty node.
    getter macro_program_inputs : MacroProgramInputs
    getter working_directory : String
    getter build_shape_identity : String
    delegate macro_program_runs, macro_read_files, macro_file_checks, list_of_requires, to: @macro_program_inputs

    # A single positive decision for all application early returns. The
    # product check is separate so it runs under the destination lock.
    def inputs_match?(program : Program, roots : Array(String), hashes : Array(String),
                      digests : Hash(String, {String, UInt32}), shape : String, threads : UInt32) : Bool
      return false if program.source_overrides || roots.empty? || roots.size != hashes.size
      return false unless @working_directory == Dir.current && @build_shape_identity == shape
      return false unless @list_of_source_roots == roots && @list_of_root_hashes == hashes
      return false unless @macro_program_inputs.required_sources(roots) == @file_fingerprints.keys.to_set
      return false if IncrementalCache.any_file_changed?(@file_fingerprints, precomputed_digests: digests, n_threads: threads)
      return false if @macro_program_inputs.direct_evidence.reason_changed(false)
      @macro_program_inputs.reason_changed(threads, program, direct_checked: true).nil?
    rescue IO::Error | ArgumentError | CrystalPath::NotFoundError
      false
    end

    # Legacy timestamp retained for decoding older records only.
    @[JSON::Field(emit_null: false)]
    getter sources_checked_at_unix_ms : Int64? = nil

    def initialize(@compiler_version : String, @codegen_target : String,
                   @flags : Array(String), @prelude : String,
                   @file_fingerprints : Hash(String, FileFingerprint),
                   @file_signatures : Hash(String, FileTopLevelSignature)? = nil,
                   @allocation_hints : AllocationHints? = nil,
                   @file_dependencies : Hash(String, Array(String))? = nil,
                   @working_directory : String = Dir.current,
                   @sources_checked_at_unix_ms : Int64? = nil,
                   @build_shape_identity : String = "",
                   @macro_program_inputs : MacroProgramInputs = MacroProgramInputs.new([] of String),
                   @list_of_source_roots : Array(String) = [] of String,
                   @list_of_root_hashes : Array(String) = [] of String)
      @input_format = INPUT_FORMAT
    end
  end

  # Manages file fingerprint cache data on disk for incremental compilation.
  # Follows the RequireWithTimestamp pattern from macros.cr and uses CacheDir
  # for storage location.
  module IncrementalCache
    CACHE_FILENAME = "incremental_cache.json"

    # The name the cache is written under while the build that produced it
    # is still linking in another process (see `Compiler::ObjectStage`).
    PENDING_CACHE_FILENAME = "incremental_cache.pending.json"

    # Buffer size for streaming file hashes without per-file heap allocations.
    HASH_BUFFER_SIZE = 65_536_u32

    # Minimum number of files to hash before fanning out across worker fibers.
    PARALLEL_HASH_THRESHOLD = 32_u8

    # Computes the content hash of *bytes*, tagged with the algorithm name so
    # records from older cache formats (empty string or untagged MD5) never
    # match and trigger a clean rebuild.
    def self.content_hash(bytes : Bytes) : String
      {% if LibLLVM::IS_LT_150 %}
        "sha256:#{Crystal::Digest::SHA256.hexdigest(bytes)}"
      {% else %}
        "blake3:#{LLVM::Blake3.hexdigest(bytes)}"
      {% end %}
    end

    # :ditto:
    def self.content_hash(content : String) : String
      content_hash(content.to_slice)
    end

    # Streams *filename* through the content hash using *buffer* so verifying
    # many files allocates no per-file content strings.
    #
    # Raises `ArgumentError` when *buffer* is empty: a read into an empty
    # buffer returns zero bytes, which would hash every file as empty.
    def self.hash_file(filename : String, buffer : Bytes = Bytes.new(HASH_BUFFER_SIZE)) : String
      hash_file_with_size(filename, buffer)[0]
    end

    private def self.check_hash_buffer(buffer : Bytes) : Nil
      raise ArgumentError.new("The hash buffer is empty: a read into it returns no bytes") if buffer.empty?
    end

    private def self.hash_file_with_size(filename : String, buffer : Bytes) : {String, UInt64}
      check_hash_buffer(buffer)
      File.open(filename, "rb") { |file| hash_stream(file, buffer) }
    end

    # A streamed macro input can exceed the maximum size of a Crystal String.
    private def self.hash_stream(file : File, buffer : Bytes) : {String, UInt64}
      total_bytes = 0_u64
      hasher = {% if LibLLVM::IS_LT_150 %}
                 Crystal::Digest::SHA256.new
               {% else %}
                 LLVM::Blake3.new
               {% end %}
      while (bytes_read = file.read(buffer)) > 0
        total_bytes += bytes_read.to_u64
        hasher.update(buffer[0, bytes_read])
      end
      {% if LibLLVM::IS_LT_150 %}
        {"sha256:#{hasher.final.hexstring}", total_bytes}
      {% else %}
        {"blake3:#{hasher.hexfinal}", total_bytes}
      {% end %}
    end

    # Load cache data from disk. Returns nil if missing, corrupt, or
    # version/target/flags mismatch.
    def self.load(cache_dir : String, compiler_version : String, codegen_target : String, flags : Array(String), prelude : String) : IncrementalCacheData?
      path = File.join(cache_dir, CACHE_FILENAME)
      return nil unless File.exists?(path)

      bytes = File.read(path)
      cache_record = IncrementalCacheData.from_json(bytes)
      cache_record.serialized_hash = content_hash(bytes)

      # Invalidate if compiler version, target, flags, or prelude changed
      return nil unless cache_record.input_format == IncrementalCacheData::INPUT_FORMAT
      return nil unless cache_record.compiler_version == compiler_version
      return nil unless cache_record.codegen_target == codegen_target
      return nil unless cache_record.flags == flags
      return nil unless cache_record.prelude == prelude

      cache_record
    rescue JSON::Error | IO::Error | ArgumentError | OverflowError
      nil
    end

    # Save cache data to disk as JSON.
    def self.save(cache_dir : String, data : IncrementalCacheData, cache_filename : String = CACHE_FILENAME) : Nil
      Dir.mkdir_p(cache_dir)
      path = File.join(cache_dir, cache_filename)
      atomic_write(path, data.to_json)
    rescue IO::Error
      # The link cannot certify a different generation of inputs.
    end

    # Replaces a record only after all its bytes have reached the file.
    def self.atomic_write(path : String, contents : String) : Nil
      temporary = "#{path}.#{Process.pid}.#{Random::Secure.hex(12)}"
      File.write(temporary, contents)
      File.rename(temporary, path)
    ensure
      File.delete?(temporary) if temporary
    end

    # Streams one already-opened snapshot and leaves it ready for decoding.
    def self.snapshot_hash(file : File) : String
      start = file.pos
      begin
        file.rewind
        hash_stream(file, Bytes.new(HASH_BUFFER_SIZE))[0]
      ensure
        file.pos = start
      end
    end

    # Computes a fingerprint for *filename* using stat info and a content hash,
    # reading the file once and recording the exact byte count hashed.
    #
    # Raises `ArgumentError` when *buffer* is empty (see `.hash_file`).
    def self.fingerprint(filename : String, buffer : Bytes = Bytes.new(HASH_BUFFER_SIZE)) : FileFingerprint
      check_hash_buffer(buffer)
      File.open(filename, "rb") do |file|
        file_info = file.info
        digest, total_bytes = hash_stream(file, buffer)

        FileFingerprint.new(
          filename: filename,
          mtime_epoch: file_info.modification_time.to_unix_ms,
          content_hash: digest,
          byte_size: total_bytes,
        )
      end
    end

    # Checks whether any file in *fingerprints* differs from its recorded
    # content hash.
    #
    # *precomputed_digests* holds `{content_hash, byte_size}` pairs already
    # read during the current compilation; those are verified directly without
    # re-reading from disk.
    #
    # For remaining files, a stat pass rejects missing files, non-regular
    # files, missing recorded hashes, and byte-size mismatches immediately,
    # and orders mtime-changed files first so edited builds fail fast. Reuse
    # (`false`) is returned only after the content hash of every file matches.
    def self.any_file_changed?(
      fingerprints : Hash(String, FileFingerprint),
      precomputed_digests : Hash(String, {String, UInt32})? = nil,
      n_threads : UInt32 = 1_u32,
    ) : Bool
      return true if fingerprints.empty?

      stat_changed = [] of FileFingerprint
      stat_unchanged = [] of FileFingerprint

      fingerprints.each do |path, fp|
        return true if fp.filename != path || fp.content_hash.empty?

        if precomputed_digests && (digest_entry = precomputed_digests[fp.filename]?)
          actual_hash, actual_size = digest_entry
          return true if actual_size != fp.byte_size || actual_hash != fp.content_hash
          next
        end

        begin
          file_info = File.info(fp.filename)
          return true unless file_info.file?
          return true if file_info.size != fp.byte_size

          if file_info.modification_time.to_unix_ms != fp.mtime_epoch
            stat_changed << fp
          else
            stat_unchanged << fp
          end
        rescue IO::Error
          return true
        end
      end

      # Check stat-changed files first so a real same-size edit fails fast
      # after hashing only the modified file(s).
      unless stat_changed.empty?
        return true if any_content_hash_mismatch?(stat_changed, n_threads)
      end

      # Verify every remaining file's content hash before allowing reuse.
      unless stat_unchanged.empty?
        return true if any_content_hash_mismatch?(stat_unchanged, n_threads)
      end

      false
    end

    private def self.file_content_matches?(fp : FileFingerprint, buffer : Bytes) : Bool
      return false if fp.content_hash.empty?

      actual_hash, total_bytes = hash_file_with_size(fp.filename, buffer)
      total_bytes == fp.byte_size && actual_hash == fp.content_hash
    rescue IO::Error
      false
    end

    private def self.any_content_hash_mismatch?(list_of_fingerprints : Array(FileFingerprint), n_threads : UInt32) : Bool
      {% unless flag?(:without_mt) %}
        count = list_of_fingerprints.size.to_u32
        worker_count = {n_threads, count}.min
        if worker_count > 1 && count >= PARALLEL_HASH_THRESHOLD
          mismatch = Atomic(Bool).new(false)
          next_index = Atomic(UInt32).new(0_u32)
          wg = WaitGroup.new

          worker_count.times do
            wg.spawn do
              buffer = Bytes.new(HASH_BUFFER_SIZE)
              loop do
                break if mismatch.get(:relaxed)
                index = next_index.add(1_u32, :relaxed)
                break if index >= count

                unless file_content_matches?(list_of_fingerprints[index], buffer)
                  mismatch.set(true, :relaxed)
                  break
                end
              end
            end
          end

          wg.wait
          return mismatch.get(:acquire)
        end
      {% end %}

      buffer = Bytes.new(HASH_BUFFER_SIZE)
      list_of_fingerprints.each do |fp|
        return true unless file_content_matches?(fp, buffer)
      end
      false
    end

    # Compare old fingerprints against a current set of files by content hash.
    # Returns the set of filenames that have changed (new, modified, or removed).
    def self.changed_files(
      old_data : IncrementalCacheData,
      current_files : Set(String),
      precomputed_digests : Hash(String, {String, UInt32})? = nil,
    ) : Set(String)
      changed = Set(String).new
      buffer = Bytes.new(HASH_BUFFER_SIZE)

      # Check for new or modified files
      current_files.each do |filename|
        old_fp = old_data.file_fingerprints[filename]?

        if old_fp.nil? || old_fp.content_hash.empty?
          changed.add(filename)
          next
        end

        if precomputed_digests && (digest_entry = precomputed_digests[filename]?)
          actual_hash, actual_size = digest_entry
          if actual_size != old_fp.byte_size || actual_hash != old_fp.content_hash
            changed.add(filename)
          end
          next
        end

        begin
          info = File.info(filename)
          if !info.file? || info.size != old_fp.byte_size || !file_content_matches?(old_fp, buffer)
            changed.add(filename)
          end
        rescue IO::Error
          changed.add(filename)
        end
      end

      # Files that were in old data but no longer present
      old_data.file_fingerprints.each_key do |filename|
        unless current_files.includes?(filename)
          changed.add(filename)
        end
      end

      changed
    end
  end

  # Extracts top-level structural signatures from the program's parsed AST.
  # This visitor walks the AST after parsing (before semantic mutation) and
  # collects type declarations, method signatures, include/extend statements,
  # constants, and top-level macro calls, grouped by source filename.
  #
  # The extracted signatures are used for Phase 6 incremental compilation:
  # if a file's content changed but its top-level signature is identical,
  # the change is "body-only" and dependent files may not need re-processing.
  class SignatureExtractor < Visitor
    # Per-file accumulated signatures.
    getter file_signatures : Hash(String, FileTopLevelSignature)

    # Intermediate per-file data collected during traversal.
    @type_decls = Hash(String, Array(TypeDeclarationSig)).new { |h, k| h[k] = [] of TypeDeclarationSig }
    @method_sigs = Hash(String, Array(MethodSig)).new { |h, k| h[k] = [] of MethodSig }
    @mixins = Hash(String, Array(String)).new { |h, k| h[k] = [] of String }
    @constants = Hash(String, Array(String)).new { |h, k| h[k] = [] of String }
    @macro_call_files = Set(String).new

    # Stack of type scope names for building fully-qualified names.
    @type_scope = [] of String

    # Nesting depth: when > 0, we are inside a def/macro body and should
    # not extract further signatures (TopLevelVisitor doesn't enter them either).
    @inside_def = 0

    def initialize
      @file_signatures = {} of String => FileTopLevelSignature
    end

    # Build the final FileTopLevelSignature map from collected data.
    # Call this after the visitor has processed the full AST.
    def build_signatures : Hash(String, FileTopLevelSignature)
      all_files = Set(String).new
      all_files.concat(@type_decls.keys)
      all_files.concat(@method_sigs.keys)
      all_files.concat(@mixins.keys)
      all_files.concat(@constants.keys)
      all_files.concat(@macro_call_files)

      all_files.each do |filename|
        @file_signatures[filename] = FileTopLevelSignature.new(
          type_declarations: @type_decls[filename]? || [] of TypeDeclarationSig,
          method_signatures: @method_sigs[filename]? || [] of MethodSig,
          mixins: @mixins[filename]? || [] of String,
          constants: @constants[filename]? || [] of String,
          has_top_level_macro_calls: @macro_call_files.includes?(filename),
        )
      end

      @file_signatures
    end

    private def current_scope_prefix : String
      @type_scope.empty? ? "" : @type_scope.join("::")
    end

    private def qualified_name(name : String) : String
      prefix = current_scope_prefix
      prefix.empty? ? name : "#{prefix}::#{name}"
    end

    private def filename_for(node : ASTNode) : String?
      node.location.try(&.original_filename)
    end

    def visit(node : ClassDef)
      return false if @inside_def > 0

      filename = filename_for(node)
      return true unless filename

      name = qualified_name(node.name.names.join("::"))
      kind = node.struct? ? "struct" : "class"
      parent = node.superclass.try(&.to_s)
      generic_params = node.type_vars || [] of String

      @type_decls[filename] << TypeDeclarationSig.new(
        name: name,
        kind: kind,
        parent: parent,
        generic_params: generic_params,
      )

      @type_scope.push(name)
      node.body.accept(self)
      @type_scope.pop

      false
    end

    def visit(node : ModuleDef)
      return false if @inside_def > 0

      filename = filename_for(node)
      return true unless filename

      name = qualified_name(node.name.names.join("::"))
      generic_params = node.type_vars || [] of String

      @type_decls[filename] << TypeDeclarationSig.new(
        name: name,
        kind: "module",
        parent: nil,
        generic_params: generic_params,
      )

      @type_scope.push(name)
      node.body.accept(self)
      @type_scope.pop

      false
    end

    def visit(node : EnumDef)
      return false if @inside_def > 0

      filename = filename_for(node)
      return true unless filename

      name = qualified_name(node.name.names.join("::"))
      base = node.base_type.try(&.to_s)

      @type_decls[filename] << TypeDeclarationSig.new(
        name: name,
        kind: "enum",
        parent: base,
        generic_params: [] of String,
      )

      # Enum members are constants -- extract member names as constants
      node.members.each do |member|
        if member.is_a?(Arg)
          @constants[filename] << qualified_name("#{node.name.names.join("::")}::#{member.name}")
        end
      end

      false
    end

    def visit(node : LibDef)
      return false if @inside_def > 0

      filename = filename_for(node)
      return true unless filename

      name = qualified_name(node.name.names.join("::"))

      @type_decls[filename] << TypeDeclarationSig.new(
        name: name,
        kind: "lib",
        parent: nil,
        generic_params: [] of String,
      )

      @type_scope.push(name)
      node.body.accept(self)
      @type_scope.pop

      false
    end

    def visit(node : Alias)
      return false if @inside_def > 0

      filename = filename_for(node)
      return true unless filename

      name = qualified_name(node.name.names.join("::"))
      value_str = node.value.to_s

      @type_decls[filename] << TypeDeclarationSig.new(
        name: name,
        kind: "alias",
        parent: value_str,
        generic_params: [] of String,
      )

      false
    end

    def visit(node : Def)
      return false if @inside_def > 0

      filename = filename_for(node)
      return false unless filename

      receiver_prefix = if (recv = node.receiver)
                          "#{recv}."
                        else
                          ""
                        end

      name = qualified_name("#{receiver_prefix}#{node.name}")

      arg_names = node.args.map(&.external_name)
      arg_restrictions = node.args.map { |arg| arg.restriction.try(&.to_s) }
      return_restriction = node.return_type.try(&.to_s)

      @method_sigs[filename] << MethodSig.new(
        name: name,
        arg_names: arg_names,
        arg_restrictions: arg_restrictions,
        return_restriction: return_restriction,
        is_abstract: node.abstract?,
      )

      # Do NOT descend into def body -- we only care about the signature
      false
    end

    def visit(node : Macro)
      return false if @inside_def > 0

      filename = filename_for(node)
      return false unless filename

      name = qualified_name(node.name)

      arg_names = node.args.map(&.external_name)
      arg_restrictions = node.args.map { |arg| arg.restriction.try(&.to_s) }

      @method_sigs[filename] << MethodSig.new(
        name: name,
        arg_names: arg_names,
        arg_restrictions: arg_restrictions,
        return_restriction: nil,
        is_abstract: false,
      )

      # Do NOT descend into macro body
      false
    end

    def visit(node : FunDef)
      return false if @inside_def > 0

      filename = filename_for(node)
      return false unless filename

      name = qualified_name(node.real_name.empty? ? node.name : node.real_name)

      arg_names = node.args.map(&.external_name)
      arg_restrictions = node.args.map { |arg| arg.restriction.try(&.to_s) }
      return_restriction = node.return_type.try(&.to_s)

      @method_sigs[filename] << MethodSig.new(
        name: name,
        arg_names: arg_names,
        arg_restrictions: arg_restrictions,
        return_restriction: return_restriction,
        is_abstract: false,
      )

      false
    end

    def visit(node : Include)
      return false if @inside_def > 0

      filename = filename_for(node)
      return false unless filename

      @mixins[filename] << "include #{node.name}"

      false
    end

    def visit(node : Extend)
      return false if @inside_def > 0

      filename = filename_for(node)
      return false unless filename

      @mixins[filename] << "extend #{node.name}"

      false
    end

    def visit(node : Assign)
      return false if @inside_def > 0

      # Only track constant assignments (target is a Path)
      if node.target.is_a?(Path)
        filename = filename_for(node)
        if filename
          target_path = node.target.as(Path)
          name = qualified_name(target_path.names.join("::"))
          @constants[filename] << name
        end
      end

      false
    end

    def visit(node : Call)
      return true if @inside_def > 0

      # A Call at the top level (outside defs) is a macro call.
      # Mark the file as having top-level macro calls.
      filename = filename_for(node)
      if filename
        @macro_call_files.add(filename)
      end

      # Continue traversal -- macro calls can expand to more definitions
      true
    end

    def visit(node : MacroExpression)
      return false if @inside_def > 0

      filename = filename_for(node)
      if filename
        @macro_call_files.add(filename)
      end

      false
    end

    def visit(node : MacroIf)
      return false if @inside_def > 0

      filename = filename_for(node)
      if filename
        @macro_call_files.add(filename)
      end

      # Visit both branches -- they might contain type/method defs
      true
    end

    def visit(node : MacroFor)
      return false if @inside_def > 0

      filename = filename_for(node)
      if filename
        @macro_call_files.add(filename)
      end

      true
    end

    def visit(node : AnnotationDef)
      return false if @inside_def > 0

      filename = filename_for(node)
      return false unless filename

      name = qualified_name(node.name.names.join("::"))

      @type_decls[filename] << TypeDeclarationSig.new(
        name: name,
        kind: "annotation",
        parent: nil,
        generic_params: [] of String,
      )

      false
    end

    def visit(node : VisibilityModifier)
      # Delegate to the inner expression
      node.exp.accept(self)
      false
    end

    def visit(node : Expressions)
      node.expressions.each(&.accept(self))
      false
    end

    def visit(node : Require)
      # Don't descend into requires -- they are handled separately
      false
    end

    # Default: visit children
    def visit(node : ASTNode)
      true
    end
  end

  # Compares two FileTopLevelSignature values and determines the kind of change.
  enum SignatureChangeKind
    # No change in signature -- body-only modification.
    BodyOnly

    # Structural change -- signature differs, dependent files need re-processing.
    Structural
  end

  module IncrementalCache
    # Compare old vs new FileTopLevelSignature for a single file.
    # Returns BodyOnly if signatures are identical, Structural if they differ.
    # Files with has_top_level_macro_calls always count as Structural.
    def self.compare_signatures(old_sig : FileTopLevelSignature, new_sig : FileTopLevelSignature) : SignatureChangeKind
      # Files with top-level macro calls always count as structural changes
      # because macros can generate arbitrary types and methods.
      if new_sig.has_top_level_macro_calls || old_sig.has_top_level_macro_calls
        return SignatureChangeKind::Structural
      end

      # Compare all structural components
      return SignatureChangeKind::Structural unless old_sig.type_declarations == new_sig.type_declarations
      return SignatureChangeKind::Structural unless old_sig.method_signatures == new_sig.method_signatures
      return SignatureChangeKind::Structural unless old_sig.mixins == new_sig.mixins
      return SignatureChangeKind::Structural unless old_sig.constants == new_sig.constants

      SignatureChangeKind::BodyOnly
    end

    # Classify all changed files into body-only vs structural changes.
    # Returns a tuple of {body_only_files, structural_files}.
    # Files not present in the old signatures are always classified as structural.
    def self.classify_changes(
      changed_files : Set(String),
      old_signatures : Hash(String, FileTopLevelSignature)?,
      new_signatures : Hash(String, FileTopLevelSignature),
    ) : {Set(String), Set(String)}
      body_only = Set(String).new
      structural = Set(String).new

      changed_files.each do |filename|
        new_sig = new_signatures[filename]?
        old_sig = old_signatures.try(&.[filename]?)

        if old_sig && new_sig
          case compare_signatures(old_sig, new_sig)
          when .body_only?
            body_only.add(filename)
          when .structural?
            structural.add(filename)
          end
        else
          # New file or file removed from signatures -- always structural
          structural.add(filename)
        end
      end

      {body_only, structural}
    end
  end

  # In-memory cache of parsed ASTs keyed by filename and content hash.
  # Used in the watch loop to skip re-parsing files that haven't changed.
  #
  # IMPORTANT: Cached ASTs must be cloned before reuse because semantic
  # analysis mutates AST nodes in place (sets types, expands macros,
  # binds nodes). ASTNode#clone performs a deep copy with location
  # preservation.
  class ParseCache
    @cache = {} of String => {content_hash: String, ast: ASTNode}
    @hits = 0
    @misses = 0

    # Returns a cloned AST if the file is cached and the content hash matches.
    # Returns nil on cache miss (file not cached or content changed).
    def get(filename : String, current_content_hash : String) : ASTNode?
      entry = @cache[filename]?
      unless entry
        @misses += 1
        return nil
      end

      unless entry[:content_hash] == current_content_hash
        @misses += 1
        return nil
      end

      @hits += 1
      entry[:ast].clone # MUST clone - semantic mutates AST nodes in place
    end

    # Store a parsed AST in the cache. The AST should be cloned before
    # storing if it will be mutated after this call.
    def store(filename : String, content_hash : String, ast : ASTNode) : Nil
      @cache[filename] = {content_hash: content_hash, ast: ast}
    end

    # Remove all cached entries.
    def clear : Nil
      @cache.clear
      @hits = 0
      @misses = 0
    end

    # Number of files currently cached.
    def size : Int32
      @cache.size
    end

    # Number of cache hits since last clear.
    def hits : Int32
      @hits
    end

    # Number of cache misses since last clear.
    def misses : Int32
      @misses
    end

    # Reset hit/miss counters (called between compilations).
    def reset_stats : Nil
      @hits = 0
      @misses = 0
    end

    # Total lookups (hits + misses).
    def total_lookups : Int32
      @hits + @misses
    end

    # Hit rate as a percentage, or 0.0 if no lookups.
    def hit_rate : Float64
      total = total_lookups
      return 0.0 if total == 0
      (@hits.to_f64 / total.to_f64) * 100.0
    end
  end
end
