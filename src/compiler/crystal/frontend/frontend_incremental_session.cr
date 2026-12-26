# crystal: strict

require "json"
require "crystal/digest/sha256"
require "./frontend_location_table"
require "./frontend_check_request"
require "./frontend_check_response"
require "./checked_source_record"
require "./target_profile"
require "./memory_limit"
require "./ast_depth"

module Crystal
  # Long-lived in-memory front-end type-checking session for WASI reactors and
  # interactive editors.
  #
  # The first check parses and type-checks the full program (recording required
  # source texts and macro-read templates in `Program#infer_reuse_record`).
  # Subsequent requests validate the entire record before reusing the
  # program. The 64th warm check starts a new generation. A refusal
  # clears the state so a retry checks the current files from scratch.
  class FrontendIncrementalSession
    # A generation exists only on a host that guarantees a fresh value on
    # every mutation. Native files and ordinary WASI mounts always rehash.
    # :nodoc:
    record FileStamp, digest : Bytes, generation : Time?

    # The compiler exposes these paths as constants. The source path can
    # change even when adding target-specific entries gives the same list.
    private record CompilerSettings,
      source_path : String,
      library_path : String,
      configured_path : String,
      cache_directory : String,
      uses_mica_regex_engine : Bool

    private def compiler_settings(program : Program) : CompilerSettings
      CompilerSettings.new(CrystalPath.default_path, CrystalLibraryPath.default_path,
        Config.path, CacheDir.instance.dir, program.uses_mica_regex_engine?)
    end

    private record KeptState,
      locations : FrontendLocationTable,
      location_count : UInt32,
      program : Program,
      cold_pool : StringPool,
      root_node : ASTNode,
      source_record : CheckedSourceRecord,
      inventory : Array(UInt32),
      stamp_count : UInt32,
      list_of_manifest_directories : Set(String),
      entry_filename : String,
      target : String,
      profile_target : String?,
      target_profile_path : String,
      prelude : String,
      list_of_defines : Array(String),
      list_of_excluded_warning_paths : Array(String),
      settings : CompilerSettings,
      working_directory : String,
      file_stamp_by_filename : Hash(String, FileStamp)

    # Requests a fresh heap before starting the next full pass. The
    # optional count distinguishes confirmation from an initial check.
    class ColdPassRequired < Exception
      getter retyped : UInt32?

      def initialize(@retyped : UInt32?)
        super("frontend requires a fresh heap")
      end
    end

    @pause_before_full = false
    private MAX_WARM_REQUESTS = 64_u8
    @warm_requests = 0_u8
    @kept_state : KeptState? = nil
    @host_tracks_generations : Bool = false
    @host_tracks_tree : Bool = false
    @verified_tree_generation : Time?

    # Captures the host's filesystem contract once. Macro inputs are live
    # and must be read again by name on each check.
    def initialize
      @environment = ENV
      {% if flag?(:wasm32) %}
        @host_tracks_generations = @environment["CRYSTAL_WASI_VFS_GENERATIONS"]? == "1"
        @host_tracks_tree = @host_tracks_generations && @environment["CRYSTAL_WASI_TREE_GENERATIONS"]? == "1"
      {% end %}
    end

    # Checks the program described by *request*, reusing the in-memory typed
    # program when possible unless `request.forces_full_recheck?` is set.
    # A checkpoint host can pause before allocating a replacement graph.
    # After rollback, pass the completed retype count for a confirmation.
    def check(request : FrontendCheckRequest, *, pause_before_full : Bool = false, confirming : UInt32? = nil) : FrontendCheckResponse
      @pause_before_full = pause_before_full
      fiber = Fiber.current
      previous_table = fiber.frontend_location_table
      previous_virtual_files = VirtualFile.current_program_files
      begin
        response = check_in_session(request, confirming, Time.instant)
        reset unless response.ok?
        response
      ensure
        @pause_before_full = false
        FrontendMemoryLimit.reset
        fiber.frontend_location_table = previous_table
        VirtualFile.current_program_files = previous_virtual_files
      end
    end

    # Returns the private table size, including macro and overflow locations.
    def retained_location_count : UInt32
      @kept_state.try(&.locations.entry_count) || 0_u32
    end

    private def check_in_session(request : FrontendCheckRequest, confirming : UInt32?, started : Time::Instant) : FrontendCheckResponse
      reset if request.forces_full_recheck? || confirming
      if limit_error = FrontendMemoryLimit.validation_error(request.memory_limit_bytes)
        return error_response(request.entry_filename, request.target, "cold_full", started, [
          FrontendDiagnostic.new(file: request.entry_filename, message: limit_error),
        ])
      end

      if request.entry_filename.empty?
        return error_response("", "", "cold_full", started, [
          FrontendDiagnostic.new(message: "entry_filename is required"),
        ])
      end

      expanded_entry = File.expand_path(request.entry_filename)
      unless File.file?(expanded_entry)
        reset
        return error_response(expanded_entry, request.target, "cold_full", started, [
          FrontendDiagnostic.new(file: expanded_entry, message: "file '#{request.entry_filename}' does not exist"),
        ])
      end

      kept = @kept_state
      @kept_state = nil
      if kept
        Fiber.current.frontend_location_table = kept.locations
        return run_incremental_check(kept, expanded_entry, request, started)
      end

      if confirming
        return run_full_check(expanded_entry, request, started, "incremental_retype", confirming)
      end
      run_full_check(expanded_entry, request, started)
    rescue ex : ArgumentError | IO::Error
      # Path expansion, host file probes and macro environment keys can
      # fail before the compiler has a source location for the diagnostic.
      error_response(request.entry_filename, request.target, "cold_full", started, [
        FrontendDiagnostic.new(file: request.entry_filename, message: "#{ex.class}: #{ex.message}"),
      ])
    end

    # Drops any kept program state so the next check runs a cold full pass.
    def reset : Nil
      if previous = @kept_state
        @kept_state = nil
        retire_program(previous.program)
      end
      @warm_requests = 0_u8
      @verified_tree_generation = nil
    end

    # The conservative collector can keep a whole generation alive through
    # a stray pointer into a single type. Cut the program's cycles after its
    # last reader has converted diagnostics to plain values.
    private def retire_program(program : Program) : Nil
      program.infer_reuse_record = nil
      program.list_of_manifest_directories.clear
      program.release_after_codegen
    end

    private def run_full_check(
      expanded_entry : String,
      request : FrontendCheckRequest,
      started : Time::Instant,
      mode : String = "cold_full",
      retyped : UInt32 = 0_u32,
    ) : FrontendCheckResponse
      reset
      if @pause_before_full
        raise ColdPassRequired.new(mode == "incremental_retype" ? retyped : nil)
      end
      locations = FrontendLocationTable.new
      Fiber.current.frontend_location_table = locations
      target_profile_content = nil
      profile = if request.target_profile_path.empty?
                  nil
                else
                  raw_profile = File.read(request.target_profile_path)
                  target_profile_content = raw_profile
                  FrontendTargetProfile.from_json(raw_profile)
                end
      profile_target = profile.try(&.target)
      resolved_target = resolve_effective_target(request.target, profile_target)

      source_code = File.read(expanded_entry)
      progress_tracker = ProgressTracker.new
      program = Program.new
      program.frontend_check = true
      program.enforce_frontend_input_limits = true
      program.filename = expanded_entry
      program.codegen_target = FrontendTargetProfile.checked_target(resolved_target)
      program.color = false
      program.progress_tracker = progress_tracker
      program.user_flags.concat(request.list_of_defines)
      program.flags.concat(request.list_of_defines)
      if loaded_profile = profile
        loaded_profile.apply(program)
      end
      FrontendTargetProfile.configure_warnings(program, request.list_of_excluded_warning_paths)

      source_record = CheckedSourceRecord.new
      entry_ast = nil
      node = progress_tracker.stage("Parse") do
        parsed = FrontendAstDepth.parse(source_code, expanded_entry, enforces_limits: true) do
          FrontendMemoryLimit.apply(request.memory_limit_bytes)
          program.define_crystal_constants
          source_record.add_source(expanded_entry, source_code)
          program.infer_reuse_record = source_record
          program.requires.add(expanded_entry)
          parser = program.new_parser(source_code)
          parser.filename = expanded_entry
          parser.parse
        end
        entry_ast = parsed

        location = Location.new(program.filename, 1, 1)
        nodes = Expressions.new([Require.new(request.prelude).at(location), parsed] of ASTNode)
        program.normalize(nodes)
      end

      typed_root = program.semantic(node)
      warnings_count = program.warnings.infos.size.to_u32

      profile_path = request.target_profile_path
      if target_profile_content
        if (source_record.text_by_filename.has_key?(profile_path) && source_record.text_by_filename[profile_path] != target_profile_content) ||
           (source_record.content_by_read_file.has_key?(profile_path) && source_record.content_by_read_file[profile_path] != target_profile_content)
          source_record.block("target profile conflicts with another input")
        end
      end
      if warnings_count == 0 && source_record.complete_for?(program) && reusable_macro_reads?(source_record)
        file_stamps = collect_file_stamps(source_record, request.target_profile_path, target_profile_content)
        @verified_tree_generation = tree_generation
        @kept_state = KeptState.new(
          locations: locations,
          location_count: locations.entry_count,
          program: program,
          cold_pool: program.string_pool,
          root_node: typed_root,
          source_record: source_record,
          inventory: source_record.inventory,
          stamp_count: file_stamps.size.to_u32,
          list_of_manifest_directories: program.list_of_manifest_directories.dup,
          entry_filename: expanded_entry,
          target: program.codegen_target.to_s,
          profile_target: profile_target,
          target_profile_path: request.target_profile_path,
          prelude: request.prelude,
          list_of_defines: request.list_of_defines.dup,
          list_of_excluded_warning_paths: request.list_of_excluded_warning_paths.dup,
          settings: compiler_settings(program),
          working_directory: Dir.current,
          file_stamp_by_filename: file_stamps,
        )
      end

      FrontendCheckResponse.new(
        status: "ok",
        mode: mode,
        entry_filename: expanded_entry,
        target: program.codegen_target.to_s,
        warnings_count: warnings_count,
        retyped_defs_count: retyped,
        elapsed_milliseconds: elapsed_ms_since(started),
      )
    rescue ex : CodeError
      @kept_state = nil
      diagnostics = program ? direct_read_errors(program, expanded_entry, entry_ast) : [] of FrontendDiagnostic
      diagnostics.concat(diagnostics_from_code_error(ex))
      error_response(expanded_entry, request.target, mode, started, diagnostics)
    rescue ex : Crystal::Error | JSON::ParseException | IO::Error | InvalidByteSequenceError
      @kept_state = nil
      if program
        diagnostics = direct_read_errors(program, expanded_entry, entry_ast)
        return error_response(expanded_entry, request.target, mode, started, diagnostics) unless diagnostics.empty?
      end
      error_response(expanded_entry, request.target, mode, started, [
        FrontendDiagnostic.new(file: expanded_entry, message: "#{ex.class}: #{ex.message}"),
      ])
    ensure
      if program && !@kept_state
        retire_program(program)
      end
    end

    # On failure, collect all directly imported missing or unreadable
    # siblings from the current entry in source order on both check paths.
    private def direct_read_errors(program : Program, entry : String, parsed : ASTNode?) : Array(FrontendDiagnostic)
      diagnostics = [] of FrontendDiagnostic
      return diagnostics unless parsed
      nodes = parsed.is_a?(Expressions) ? parsed.expressions : [parsed] of ASTNode
      nodes.each do |node|
        next unless node.is_a?(Require)
        query = node.string
        next unless query.starts_with?("./") && !query.ends_with?('*')
        files = begin
          program.find_in_path(query, entry)
        rescue CrystalPath::NotFoundError
          relative = query.ends_with?(".cr") ? query : "#{query}.cr"
          [File.expand_path(relative, File.dirname(entry))]
        end
        next unless files
        files.each do |file|
          File.read(file)
        rescue ex : IO::Error
          diagnostics << file_read_diagnostic(file, ex)
        end
      end
      diagnostics
    end

    private def run_incremental_check(
      kept : KeptState,
      expanded_entry : String,
      request : FrontendCheckRequest,
      started : Time::Instant,
    ) : FrontendCheckResponse
      program = kept.program
      VirtualFile.current_program_files = program.virtual_files

      record = kept.source_record
      unless record.complete_for?(program) && kept.inventory == record.inventory &&
             kept.stamp_count == kept.file_stamp_by_filename.size &&
             kept.list_of_manifest_directories == program.list_of_manifest_directories
        raise InferReuse::Refusal.new("incomplete frontend evidence")
      end
      @warm_requests += 1_u8
      list_of_read_diagnostics = [] of FrontendDiagnostic
      verify_matching_request(kept, expanded_entry, request, list_of_read_diagnostics)
      unless list_of_read_diagnostics.empty?
        return run_full_check(expanded_entry, request, started, "incremental_retype")
      end

      # A warm request has the same admission order as a cold one. Keep
      # these bytes for the comparison so the entry is read only once.
      changed_entry = read_changed_file(expanded_entry, kept)
      if changed_entry && !changed_entry.valid_encoding?
        return run_full_check(expanded_entry, request, started, "incremental_retype")
      end
      FrontendMemoryLimit.apply(request.memory_limit_bytes)
      list_of_modified_files = collect_modified_files(kept, changed_entry, list_of_read_diagnostics)
      macro_read_refusal = verify_macro_read_files(kept, list_of_read_diagnostics)

      unless list_of_read_diagnostics.empty?
        @kept_state = nil
        # A deleted input may have disappeared from the program as well.
        return run_full_check(expanded_entry, request, started, "incremental_retype")
      end

      if refusal_reason = macro_read_refusal
        raise InferReuse::Refusal.new(refusal_reason)
      end

      verify_macro_inputs_unchanged(kept)
      if list_of_modified_files.empty?
        if @warm_requests >= MAX_WARM_REQUESTS || kept.locations.entry_count != kept.location_count
          return run_full_check(expanded_entry, request, started)
        end
        @kept_state = kept
        return FrontendCheckResponse.new(
          status: "ok",
          mode: "unchanged",
          entry_filename: expanded_entry,
          target: kept.target,
          warnings_count: program.warnings.infos.size.to_u32,
          retyped_defs_count: 0_u32,
          elapsed_milliseconds: elapsed_ms_since(started),
        )
      end

      run_full_check(expanded_entry, request, started)
    rescue CodeError
      # Only a fresh traversal can decide the diagnostic stack and whether
      # a formerly instantiated method is still reachable.
      run_full_check(expanded_entry, request, started, "incremental_retype")
    rescue ex : InferReuse::Refusal
      @kept_state = nil
      FrontendCheckResponse.new(
        status: "refused",
        mode: "refused",
        entry_filename: expanded_entry,
        target: kept.target,
        elapsed_milliseconds: elapsed_ms_since(started),
        refusal_reason: ex.message || "incremental re-typing refused",
      )
    rescue Crystal::Error | IO::Error | InvalidByteSequenceError
      run_full_check(expanded_entry, request, started, "incremental_retype")
    ensure
      published = @kept_state
      if published && published.program.same?(kept.program)
        kept.program.string_pool = kept.cold_pool
      else
        retire_program(kept.program)
      end
    end

    private def resolve_effective_target(request_target : String, profile_target : String?) : String
      if !request_target.empty?
        request_target
      elsif profile_target
        profile_target
      else
        Config.host_target.to_s
      end
    end

    private def verify_matching_request(
      kept : KeptState,
      expanded_entry : String,
      request : FrontendCheckRequest,
      list_of_read_diagnostics : Array(FrontendDiagnostic),
    ) : Nil
      raise InferReuse::Refusal.new("entry file changed") unless expanded_entry == kept.entry_filename
      raise InferReuse::Refusal.new("prelude changed") unless request.prelude == kept.prelude
      # CrystalPath appends the first existing lib_c/<arch>-<os> directory.
      # A new target directory can change that choice with identical ENV.
      path = CrystalPath.new(codegen_target: kept.program.codegen_target)
      unless Dir.current == kept.working_directory && path.entries == kept.program.crystal_path.entries
        raise InferReuse::Refusal.new("CRYSTAL_PATH changed")
      end
      raise InferReuse::Refusal.new("target profile changed") unless request.target_profile_path == kept.target_profile_path
      unless request.target_profile_path.empty?
        begin
          if read_changed_file(request.target_profile_path, kept)
            raise InferReuse::Refusal.new("target profile content changed")
          end
        rescue ex : IO::Error
          list_of_read_diagnostics << file_read_diagnostic(request.target_profile_path, ex)
        end
      end
      raise InferReuse::Refusal.new("defines changed") unless request.list_of_defines == kept.list_of_defines
      unless request.list_of_excluded_warning_paths == kept.list_of_excluded_warning_paths
        raise InferReuse::Refusal.new("excluded warning paths changed")
      end
      effective_target = FrontendTargetProfile.checked_target(resolve_effective_target(request.target, kept.profile_target)).to_s
      unless effective_target == kept.target
        raise InferReuse::Refusal.new("target changed")
      end
      unless compiler_settings(kept.program) == kept.settings
        raise InferReuse::Refusal.new("compiler settings changed")
      end
      if blocked = kept.source_record.blocked_reason
        raise InferReuse::Refusal.new(blocked)
      end
    end

    # A special file can yield different bytes without a new file version.
    # Optional reads can also return nil for an invalid host path.
    private def reusable_macro_reads?(record : CheckedSourceRecord) : Bool
      record.content_by_read_file.all? do |filename, contents|
        next false if filename.includes?('\0')
        if observed_file = File.info?(filename)
          observed_file.file?
        else
          contents.nil?
        end
      end
    end

    private def optional_read_changed?(filename : String) : Bool
      observed_file = File.info?(filename)
      return false unless observed_file
      return true unless observed_file.file?
      # Repeat the same read as read_file?. An existing regular file may
      # still be unreadable, in which case the macro continues to see nil.
      File.read(filename)
      true
    rescue IO::Error
      false
    end

    private def verify_macro_read_files(
      kept : KeptState,
      list_of_read_diagnostics : Array(FrontendDiagnostic),
    ) : String?
      refusal_reason : String? = nil
      kept.source_record.content_by_read_file.each do |filename, expected_content|
        begin
          changed = if expected_content
                      !File.file?(filename) || !read_changed_file(filename, kept).nil?
                    else
                      optional_read_changed?(filename)
                    end
        rescue ex : IO::Error
          list_of_read_diagnostics << file_read_diagnostic(filename, ex)
          next
        end
        if changed
          refusal_reason ||= "macro-read file #{filename} changed"
        end
      end
      refusal_reason
    end

    private def verify_macro_inputs_unchanged(kept : KeptState) : Nil
      record = kept.source_record
      program = kept.program

      generation = tree_generation
      unless generation && generation == @verified_tree_generation
        record.list_of_requires.each do |result|
          found = begin
            program.find_in_path(result.filename, result.relative_to)
          rescue Crystal::Error
            nil
          end
          # Empty wildcard matches are valid. A failed lookup is distinct.
          unless found && found == result.list_of_found_files
            raise InferReuse::Refusal.new("require \"#{result.filename}\" resolves to different files")
          end
        end
        @verified_tree_generation = generation
      end

      program.list_of_manifest_directories.each do |directory|
        unless Dir.exists?(directory)
          raise InferReuse::Refusal.new("manifest directory #{directory} disappeared")
        end
      end

      record.env_value_by_name.each do |var_name, expected_value|
        unless @environment[var_name]? == expected_value
          raise InferReuse::Refusal.new("environment variable #{var_name} changed")
        end
      end

      record.existence_by_checked_file.each do |filename, expected_exists|
        unless File.exists?(filename) == expected_exists
          raise InferReuse::Refusal.new("checked file #{filename} existence changed")
        end
      end

      {% if flag?(:wasm32) %}
        unless record.output_by_command.empty?
          raise InferReuse::Refusal.new("macro command output cannot be re-verified on WASI")
        end
      {% else %}
        record.output_by_command.each do |command, expected_output|
          current_output = begin
            text = `#{command}`
            $?.success? ? text : nil
          rescue IO::Error
            nil
          end
          unless current_output == expected_output
            raise InferReuse::Refusal.new("macro command `#{command}` output changed")
          end
        end
      {% end %}

      return if record.list_of_program_runs.empty?
      {% if flag?(:without_llvm) %}
        verified_helpers = Set(String).new
      {% end %}
      record.list_of_program_runs.each do |run|
        {% if flag?(:without_llvm) %}
          # A relative helper lookup participates in require verification.
          # Absolute paths and the stdlib marker still need validation.
          if verified_helpers.add?(run.filename)
            unless File.file?(run.filename) && program.stdlib_ecr_process_script?(run.filename)
              raise InferReuse::Refusal.new("macro program #{run.filename} is no longer a stdlib helper")
            end
          end
          next if run.list_of_arguments.size == 2 && record.content_by_read_file.has_key?(run.list_of_arguments[0])
        {% end %}
        check_macro_program_run(program, run)
      end
    end

    private def check_macro_program_run(
      program : Program,
      run : InferReuse::SourceRecord::ProgramRun,
    ) : Nil
      # A nested compilation creates files of its own. Its locations and
      # virtual files belong to the replay, never the retained generation.
      fiber = Fiber.current
      previous = fiber.frontend_location_table
      current_output = begin
        fiber.frontend_location_table = FrontendLocationTable.new
        result = program.macro_run(run.filename, run.list_of_arguments)
        result.status.success? ? result.stdout : nil
      rescue ex : CodeError
        # A current source error needs its parent run frame. Replay the
        # whole entry on a fresh program before serializing its diagnostics.
        raise ex
      rescue ex : Crystal::Error | IO::Error
        raise InferReuse::Refusal.new("macro program #{run.filename} failed: #{ex.message}")
      ensure
        fiber.frontend_location_table = previous
        VirtualFile.current_program_files = program.virtual_files
      end
      unless current_output == run.output
        raise InferReuse::Refusal.new("macro program #{run.filename} output changed")
      end
    end

    private def collect_modified_files(
      kept : KeptState,
      changed_entry : String?,
      list_of_read_diagnostics : Array(FrontendDiagnostic),
    ) : Array({String, String, String})
      record = kept.source_record
      list_of_modified = [] of {String, String, String}
      record.text_by_filename.each do |filename, old_text|
        new_text = begin
          filename == kept.entry_filename ? changed_entry : read_changed_file(filename, kept)
        rescue ex : IO::Error
          list_of_read_diagnostics << file_read_diagnostic(filename, ex)
          next
        end
        next unless new_text
        list_of_modified << {filename, old_text, new_text}
      end
      list_of_modified
    end

    private def file_read_diagnostic(filename : String, ex : IO::Error) : FrontendDiagnostic
      detail = ex.message || "I/O error"
      message = detail.includes?(filename) ? "#{ex.class}: #{detail}" : "#{ex.class}: #{filename}: #{detail}"
      FrontendDiagnostic.new(file: filename, message: message)
    end

    private def file_stamp(filename : String, contents : String) : FileStamp
      generation = File.info(filename).modification_time if @host_tracks_generations
      FileStamp.new(Crystal::Digest::SHA256.digest(contents), generation)
    end

    # Use the bytes read by the parser as the baseline. Read once per check
    # so a replacement between hashing and parsing cannot race.
    private def read_changed_file(filename : String, kept : KeptState) : String?
      expected = kept.file_stamp_by_filename[filename]?
      if expected && (generation = expected.generation)
        return nil if File.info(filename).modification_time == generation
      end
      contents = File.read(filename)
      current = file_stamp(filename, contents)
      if expected && current.digest == expected.digest
        kept.file_stamp_by_filename[filename] = current if current.generation
        return nil
      end
      contents
    end

    # The browser stamps the preopened root on every namespace mutation,
    # including creation outside the directory containing a resolved file.
    # Older hosts and native filesystems always repeat the lookups.
    private def tree_generation : Time?
      File.info("/").modification_time if @host_tracks_tree
    end

    private def collect_file_stamps(
      source_record : InferReuse::SourceRecord,
      target_profile_path : String,
      target_profile_content : String?,
    ) : Hash(String, FileStamp)
      stamps = {} of String => FileStamp
      source_record.text_by_filename.each do |filename, text|
        stamps[filename] = file_stamp(filename, text)
      end
      source_record.content_by_read_file.each do |filename, text|
        stamps[filename] = file_stamp(filename, text) if text
      end
      if target_profile_content
        stamps[target_profile_path] = file_stamp(target_profile_path, target_profile_content)
      end
      stamps
    end

    private def diagnostics_from_code_error(error : CodeError) : Array(FrontendDiagnostic)
      error.color = false
      Array(FrontendDiagnostic).from_json(error.to_json)
    end

    private def error_response(
      entry_filename : String,
      target : String,
      mode : String,
      started : Time::Instant,
      list_of_diagnostics : Array(FrontendDiagnostic),
    ) : FrontendCheckResponse
      FrontendCheckResponse.new(
        status: "error",
        mode: mode,
        entry_filename: entry_filename,
        target: target,
        elapsed_milliseconds: elapsed_ms_since(started),
        list_of_diagnostics: list_of_diagnostics,
      )
    end

    private def elapsed_ms_since(started : Time::Instant) : UInt64
      (Time.instant - started).total_milliseconds.round.to_u64
    end
  end
end
