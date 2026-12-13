require "json"
require "crystal/digest/sha256"
require "./frontend_location_table"

module Crystal
  # Typed JSON request consumed by `FrontendIncrementalSession` and the WASI
  # reactor entry point (`src/compiler/frontend_reactor.cr`).
  struct FrontendCheckRequest
    include JSON::Serializable

    getter entry_filename : String = ""
    getter target : String = ""
    getter target_profile_path : String = ""
    getter prelude : String = "prelude"
    getter list_of_defines : Array(String) = [] of String
    getter list_of_excluded_warning_paths : Array(String) = [] of String
    getter memory_limit_bytes : Int64 = 0_i64
    @[JSON::Field(key: "force_full")]
    getter? forces_full_recheck : Bool = false

    # Defaults to the host target and prelude. Empty warning exclusions
    # suppress library warnings. A forced check replaces the retained program.
    def initialize(
      @entry_filename : String = "",
      @target : String = "",
      @target_profile_path : String = "",
      @prelude : String = "prelude",
      @list_of_defines : Array(String) = [] of String,
      @list_of_excluded_warning_paths : Array(String) = [] of String,
      @memory_limit_bytes : Int64 = 0_i64,
      @forces_full_recheck : Bool = false,
    )
    end
  end

  # One compiler diagnostic serialized in the JSON response.
  struct FrontendDiagnostic
    include JSON::Serializable

    getter file : String = ""
    getter line : UInt32? = nil
    getter column : UInt32? = nil
    getter size : UInt32? = nil
    getter message : String = ""

    # Describes an error with optional source coordinates and span.
    def initialize(
      @file : String = "",
      @line : UInt32? = nil,
      @column : UInt32? = nil,
      @size : UInt32? = nil,
      @message : String = "",
    )
    end
  end

  # Typed JSON response produced by `FrontendIncrementalSession#check`.
  struct FrontendCheckResponse
    include JSON::Serializable

    EXIT_OK      = 0_u8
    EXIT_ERROR   = 1_u8
    EXIT_REFUSED = 2_u8

    getter status : String = "ok"
    getter mode : String = "cold_full"
    getter entry_filename : String = ""
    getter target : String = ""
    getter warnings_count : UInt32 = 0_u32
    getter retyped_defs_count : UInt32 = 0_u32
    getter elapsed_milliseconds : UInt64 = 0_u64
    getter refusal_reason : String = ""
    getter list_of_diagnostics : Array(FrontendDiagnostic) = [] of FrontendDiagnostic

    # Defaults to a successful cold check with zero counts and no diagnostics.
    def initialize(
      @status : String = "ok",
      @mode : String = "cold_full",
      @entry_filename : String = "",
      @target : String = "",
      @warnings_count : UInt32 = 0_u32,
      @retyped_defs_count : UInt32 = 0_u32,
      @elapsed_milliseconds : UInt64 = 0_u64,
      @refusal_reason : String = "",
      @list_of_diagnostics : Array(FrontendDiagnostic) = [] of FrontendDiagnostic,
    )
    end

    # Returns `true` when the front-end check succeeded without errors or refusal.
    def ok? : Bool
      @status == "ok"
    end

    # Returns `true` when incremental re-typing was refused and requires a cold check.
    def refused? : Bool
      @status == "refused"
    end

    # Returns the process-style exit code (`EXIT_OK`, `EXIT_REFUSED`, or `EXIT_ERROR`).
    def exit_code : UInt8
      return EXIT_OK if ok?
      return EXIT_REFUSED if refused?
      EXIT_ERROR
    end
  end

  # Long-lived in-memory front-end type-checking session for WASI reactors and
  # interactive editors.
  #
  # The first check parses and type-checks the full program (recording required
  # source texts and macro-read templates in `Program#infer_reuse_record`).
  # Subsequent requests validate the complete dependency record. A simple
  # literal edit can retain a retyped graph. More complex method edits get
  # fresh semantic confirmation. The 64th warm request replaces the graph.
  # Structural edits return `status: "refused"` so the host can retry cold.
  class FrontendIncrementalSession
    private class MethodBodyEligibilityVisitor < Visitor
      getter refusal_reason : String? = nil
      getter list_of_instance_var_assignments = [] of {String, String}

      def initialize(@allows_instance_var_assignments : Bool = false)
      end

      def visit(node : ASTNode) : Bool
        true
      end

      def visit(node : Assign) : Bool
        check_target(node.target, node.value.to_s)
        true
      end

      def visit(node : OpAssign) : Bool
        check_target(node.target, "#{node.op}= #{node.value}")
        true
      end

      def visit(node : MultiAssign) : Bool
        node.targets.each { |target| check_target(target) }
        true
      end

      def visit(node : TypeDeclaration | UninitializedVar) : Bool
        check_target(node.var)
        true
      end

      def visit(node : MacroExpression | MacroIf | MacroFor | MacroLiteral | MacroVerbatim) : Bool
        @refusal_reason ||= "has macro control syntax in its body"
        false
      end

      def visit(node : Yield) : Bool
        @refusal_reason ||= "yields to a block"
        true
      end

      private def check_target(target : ASTNode, value_text : String = "") : Nil
        if target.is_a?(InstanceVar)
          @list_of_instance_var_assignments << {target.name, value_text}
          unless @allows_instance_var_assignments && !value_text.empty?
            @refusal_reason ||= "assigns instance variable #{target.name}"
          end
        elsif target.is_a?(ClassVar)
          @refusal_reason ||= "assigns class variable #{target.name}"
        elsif target.is_a?(Global)
          @refusal_reason ||= "assigns global variable #{target.name}"
        end
      end
    end

    # A generation exists only on a host that guarantees a fresh value on
    # every mutation. Native files and ordinary WASI mounts always rehash.
    # :nodoc:
    record FileStamp, digest : Bytes, generation : Time?

    private alias BodyRead = InferReuse::SourceRecord::DefBodyRead

    # Only this producer can publish reusable evidence. Attempts are counted
    # at interpreter boundaries, before dispatch into the recording methods.
    class CheckedSourceRecord < InferReuse::SourceRecord
      @completed = 0_u64
      @run_by_input = {} of Program::MacroProgramRun => ProgramRun

      # Records an ordered lookup, including successful empty matches.
      def add_require(filename : String, relative_to : String?, list_of_found_files : Array(String)?) : Nil
        super
        last = list_of_requires.last?
        complete(last && last.filename == filename && last.relative_to == relative_to && last.list_of_found_files == list_of_found_files ? true : false)
      end

      # Checks that repeated invocations agree on successful output.
      def add_program_run(filename : String, list_of_arguments : Array(String), output : String?) : Nil
        key = Program::MacroProgramRun.new(filename, list_of_arguments)
        run = ProgramRun.new(filename, list_of_arguments, output)
        if previous = @run_by_input[key]?
          if previous.output != output
            list_of_program_runs << run
            block("conflicting helper observations")
          end
        else
          list_of_program_runs << run
          @run_by_input[key] = run
        end
        complete(!output.nil? && @run_by_input.has_key?(key))
      end

      # Records unset variables separately from empty strings.
      def add_env_read(name : String, value : String?) : Nil
        super
        complete(env_value_by_name.has_key?(name) && env_value_by_name[name] == value)
      end

      # Records exact bytes or an explicit missing file.
      def add_file_read(filename : String, content : String?) : Nil
        super
        complete(content_by_read_file.has_key?(filename) && content_by_read_file[filename] == content)
      end

      # Checks the result of an existence test, including false.
      def add_file_check(filename : String, exists : Bool) : Nil
        super
        complete(existence_by_checked_file.has_key?(filename) && existence_by_checked_file[filename] == exists)
      end

      # Requires a successful, consistent command result.
      def add_command_output(command : String, output : String?) : Nil
        super
        complete(output != nil && output_by_command[command]? == output)
      end

      private def complete(matches : Bool) : Nil
        block("incomplete or conflicting frontend observations") unless matches
        @completed += 1_u64
      end

      # Checks interpreter attempts and independent source and run inventories.
      def complete_for?(program : Program) : Bool
        return false if blocked_reason || @completed != program.frontend_observations
        return false unless program.requires.size == text_by_filename.size
        return false unless program.requires.all? { |file| text_by_filename.has_key?(file) }
        return false unless content_by_read_file.all? do |path, value|
                              !text_by_filename.has_key?(path) || text_by_filename[path] == value
                            end
        runs = program.set_of_macro_program_runs
        runs.size == list_of_program_runs.size && list_of_program_runs.all? do |run|
          runs.includes?(Program::MacroProgramRun.new(run.filename, run.list_of_arguments))
        end
      end

      # Each collection is append-only during cold analysis. Retyping is
      # allowed to replace values at existing source keys only.
      def inventory : Array(UInt32)
        [
          text_by_filename.size.to_u32, list_of_requires.size.to_u32,
          env_value_by_name.size.to_u32, content_by_read_file.size.to_u32,
          existence_by_checked_file.size.to_u32, output_by_command.size.to_u32,
          list_of_program_runs.size.to_u32, list_of_def_body_reads.size.to_u32,
          line_reads_by_filename.size.to_u32, responds_to_names.size.to_u32,
          overrides_read_type_by_id.size.to_u32, list_of_method_list_expansions.size.to_u32,
          uncached_call_names.size.to_u32, type_list_read_type_by_id.size.to_u32,
          constant_name_reads_by_type_id.size.to_u32,
        ]
      end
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
      directory_count : UInt32,
      entry_filename : String,
      target : String,
      profile_target : String,
      target_profile_path : String,
      prelude : String,
      list_of_defines : Array(String),
      list_of_excluded_warning_paths : Array(String),
      working_directory : String,
      body_reads_by_filename : Hash(String, Array(BodyRead)),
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
        response = check_in_session(request, confirming)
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

    private def check_in_session(request : FrontendCheckRequest, confirming : UInt32?) : FrontendCheckResponse
      started = Time.instant
      reset if request.forces_full_recheck? || confirming
      if limit_error = FrontendMemoryLimit.validation_error(request.memory_limit_bytes)
        return error_response(request.entry_filename, request.target, "cold_full", started, [
          FrontendDiagnostic.new(file: request.entry_filename, message: limit_error),
        ])
      end
      FrontendMemoryLimit.apply(request.memory_limit_bytes)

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

    # Returns the number of replaced definition IDs retained on the kept
    # `Program` (`0` after each completed LLVM-free incremental edit).
    def retained_replaced_def_ids_count : UInt32
      @kept_state.try(&.program.infer_reuse_replaced_def_ids.size.to_u32) || 0_u32
    end

    # Returns the number of `Def` instances retained in the kept program's
    # `CleanupTransformer` deduplication set.
    def retained_cleanup_defs_count : UInt32
      @kept_state.try(&.program.cleanup_transformer.transformed_defs_count) || 0_u32
    end

    private def run_full_check(
      expanded_entry : String,
      request : FrontendCheckRequest,
      started : Time::Instant,
      mode : String = "cold_full",
      retyped : UInt32 = 0_u32,
    ) : FrontendCheckResponse
      if @pause_before_full
        raise ColdPassRequired.new(mode == "incremental_retype" ? retyped : nil)
      end
      reset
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
      profile_target = profile ? profile.target : ""
      resolved_target = resolve_effective_target(request.target, profile_target)

      source_code = File.read(expanded_entry)
      unless source_code.valid_encoding?
        raise SyntaxException.new("malformed UTF-8 source", 1, 1, expanded_entry)
      end
      progress_tracker = ProgressTracker.new
      program = Program.new
      program.frontend_check = true
      program.enforce_frontend_ast_depth = true
      program.filename = expanded_entry
      program.codegen_target = FrontendTargetProfile.checked_target(resolved_target)
      program.color = false
      program.progress_tracker = progress_tracker
      program.user_flags.concat(request.list_of_defines)
      program.flags.concat(request.list_of_defines)
      if loaded_profile = profile
        loaded_profile.apply(program)
      end
      if request.list_of_excluded_warning_paths.empty?
        program.warnings.exclude_lib_path = true
        program.crystal_path.entries.each do |entry|
          expanded_entry_dir = File.expand_path(entry)
          if File.basename(expanded_entry_dir) == "lib"
            program.warnings.exclude_path(expanded_entry_dir)
          end
        end
      else
        program.warnings.exclude_lib_path = false
        request.list_of_excluded_warning_paths.each do |path|
          program.warnings.exclude_path(path)
        end
      end
      program.define_crystal_constants

      source_record = CheckedSourceRecord.new
      source_record.add_source(expanded_entry, source_code)
      program.infer_reuse_record = source_record

      entry_ast = nil
      node = progress_tracker.stage("Parse") do
        program.requires.add(expanded_entry)
        parser = program.new_parser(source_code)
        parser.filename = expanded_entry
        parsed = parser.parse
        entry_ast = parsed
        FrontendAstDepth.check(parsed, expanded_entry)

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
      if warnings_count == 0 && source_record.complete_for?(program)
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
          directory_count: program.list_of_manifest_directories.size.to_u32,
          entry_filename: expanded_entry,
          target: program.codegen_target.to_s,
          profile_target: profile_target,
          target_profile_path: request.target_profile_path,
          prelude: request.prelude,
          list_of_defines: request.list_of_defines.dup,
          list_of_excluded_warning_paths: request.list_of_excluded_warning_paths.dup,
          working_directory: Dir.current,
          body_reads_by_filename: index_body_reads(source_record),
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

    # A simple literal can change width only on a line devoted to the
    # replacement body. No locations on subsequent lines can move.
    private def literal_edit?(edits : Array(InferReuse::FileEdit), files : Array({String, String, String})) : Bool
      return false unless edits.size == 1 && edits.first.list_of_changed_defs.size == 1
      changed = edits.first.list_of_changed_defs.first
      return false unless changed.old_first_line == changed.old_last_line
      old_body = changed.old_def.body
      new_body = changed.new_def.body
      if old_body.is_a?(Call) && new_body.is_a?(Call)
        return false if old_body.block || new_body.block || old_body.block_arg || new_body.block_arg
        return false if old_body.named_args || new_body.named_args
        return false if old_body.args.empty? || old_body.args.size != new_body.args.size
        return false unless old_body.name == new_body.name && old_body.obj == new_body.obj
        return false unless old_body.args[1..] == new_body.args[1..]
        old_body = old_body.args.first
        new_body = new_body.args.first
      end
      return false unless old_body.is_a?(NumberLiteral) && new_body.is_a?(NumberLiteral)
      return false unless old_body.kind.i32? && new_body.kind.i32?
      before = old_body.value
      after = new_body.value
      return false unless before.bytesize.in?(1..10) && after.bytesize.in?(1..10)
      return false unless before.each_char.all?(&.ascii_number?) && after.each_char.all?(&.ascii_number?)
      return false unless before.to_i32? && after.to_i32?
      _, old_text, new_text = files.first
      index = changed.old_first_line - 1
      old_line = old_text.lines[index]?
      new_line = new_text.lines[index]?
      return false unless old_line && new_line
      # Match the exact literal at the parsed column, including the
      # unmodified prefix and suffix. Multibyte prefixes fall back safely.
      location = old_body.location
      return false unless location && location.line_number == changed.old_first_line
      offset = location.column_number - 1
      return false if offset < 0 || offset + before.bytesize > old_line.bytesize
      return false unless old_line.byte_slice(offset, before.bytesize) == before
      new_line == old_line.byte_slice(0, offset) + after + old_line.byte_slice(offset + before.bytesize)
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
      unless record.complete_for?(program) && kept.inventory == record.inventory && kept.stamp_count == kept.file_stamp_by_filename.size && kept.directory_count == program.list_of_manifest_directories.size
        raise InferReuse::Refusal.new("incomplete frontend evidence")
      end
      @warm_requests += 1_u8
      list_of_read_diagnostics = [] of FrontendDiagnostic
      verify_matching_request(kept, expanded_entry, request, list_of_read_diagnostics)
      list_of_modified_files = collect_modified_files(kept, list_of_read_diagnostics)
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

      # The depth check and both FileEditComparison parsers share one
      # temporary pool. The surviving AST owns the strings it uses.
      program.string_pool = StringPool.new

      # Parse each modified file first so syntax and AST-depth violations
      # surface as direct line-numbered diagnostics rather than a generic refusal.
      list_of_modified_files.each do |(filename, _old_text, new_text)|
        unless new_text.valid_encoding?
          return run_full_check(expanded_entry, request, started, "incremental_retype")
        end
        parser = program.new_parser(new_text)
        parser.filename = filename
        parsed = parser.parse
        FrontendAstDepth.check(parsed, filename)
      end

      list_of_edits = list_of_modified_files.map do |(filename, old_text, new_text)|
        edit = InferReuse::FileEditComparison.new(program, filename, old_text, new_text).run(track_versions: false)
        unless edit.bodies_only?
          raise InferReuse::Refusal.new("#{filename} added or removed methods")
        end
        edit
      end

      # A line move needs a new location map. Rebuild the private program
      # instead of shifting live locations in other sessions and retaining
      # every earlier version globally. Same-line edits stay incremental.
      if list_of_edits.any? { |edit| !edit.line_shift.identity? }
        return run_full_check(expanded_entry, request, started)
      end

      simple = literal_edit?(list_of_edits, list_of_modified_files)
      symbol_count = program.symbols.size.to_u32
      type_count = program.after_inference_types.size.to_u32
      generic_count = program.generic_instance_count.to_u32
      observations = program.frontend_observations
      simultaneous = list_of_edits.size > 1 || list_of_edits.first.list_of_changed_defs.size > 1
      retyped_count = begin
        apply_method_body_edits(kept, list_of_edits, simple)
      rescue LostCallee
        return run_full_check(expanded_entry, request, started)
      rescue ex : InferReuse::Refusal
        raise ex unless simultaneous
        return run_full_check(expanded_entry, request, started)
      end
      if kept.locations.entry_count != kept.location_count || program.symbols.size != symbol_count
        return run_full_check(expanded_entry, request, started)
      end
      # The incremental pass verified each old specialization. Only a
      # fixed-shape edit can certify reachability and lifetime on its own.
      unless simple && retyped_count > 0 && @warm_requests < MAX_WARM_REQUESTS &&
             type_count == program.after_inference_types.size.to_u32 && generic_count == program.generic_instance_count.to_u32 &&
             observations == program.frontend_observations && record.complete_for?(program) && kept.inventory == record.inventory
        return run_full_check(expanded_entry, request, started, "incremental_retype", retyped_count)
      end
      list_of_modified_files.each do |(filename, _old_text, new_text)|
        kept.source_record.text_by_filename[filename] = new_text
        kept.file_stamp_by_filename[filename] = file_stamp(filename, new_text)
      end

      @kept_state = kept
      FrontendCheckResponse.new(
        status: "ok",
        mode: "incremental_retype",
        entry_filename: expanded_entry,
        target: kept.target,
        warnings_count: program.warnings.infos.size.to_u32,
        retyped_defs_count: retyped_count,
        elapsed_milliseconds: elapsed_ms_since(started),
      )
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

    private def resolve_effective_target(request_target : String, profile_target : String) : String
      if !request_target.empty?
        request_target
      elsif !profile_target.empty?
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
      if blocked = kept.source_record.blocked_reason
        raise InferReuse::Refusal.new(blocked)
      end
    end

    private def verify_macro_read_files(
      kept : KeptState,
      list_of_read_diagnostics : Array(FrontendDiagnostic),
    ) : String?
      refusal_reason : String? = nil
      kept.source_record.content_by_read_file.each do |filename, expected_content|
        begin
          changed = if File.file?(filename)
                      expected_content.nil? || !read_changed_file(filename, kept).nil?
                    else
                      !expected_content.nil?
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
          rescue IO::Error | File::Error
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
      {% else %}
        program.compiled_macros_cache.clear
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
      rescue ex : Crystal::Error | IO::Error | File::Error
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
      list_of_read_diagnostics : Array(FrontendDiagnostic),
    ) : Array({String, String, String})
      record = kept.source_record
      list_of_modified = [] of {String, String, String}
      record.text_by_filename.each do |filename, old_text|
        new_text = begin
          read_changed_file(filename, kept)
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

    # Keep the outermost ranges. In ascending end order, a new range
    # covers every previous range that starts at or after its start.
    # Both endpoints then increase, so only one candidate needs testing.
    private def index_body_reads(record : InferReuse::SourceRecord) : Hash(String, Array(BodyRead))
      by_filename = {} of String => Array(BodyRead)
      record.list_of_def_body_reads.group_by(&.filename).each do |filename, reads|
        ranges = [] of BodyRead
        reads.sort_by!(&.last_line).each do |read|
          while previous = ranges.last?
            break if previous.first_line < read.first_line
            ranges.pop
          end
          ranges << read
        end
        by_filename[filename] = ranges
      end
      by_filename
    end

    private def apply_method_body_edits(
      kept : KeptState,
      list_of_edits : Array(InferReuse::FileEdit),
      simple : Bool,
    ) : UInt32
      program = kept.program
      record = kept.source_record
      read_count = record.list_of_def_body_reads.size.to_u32

      list_of_edits.each do |edit|
        if reads = kept.body_reads_by_filename[edit.filename]?
          edit.list_of_changed_defs.each do |changed|
            first_overlap = reads.bsearch_index { |read| read.last_line >= changed.old_line }
            next unless first_overlap
            read = reads[first_overlap]
            if read.first_line <= changed.old_last_line + 1
              raise InferReuse::Refusal.new("a macro inspected method '#{read.name}'")
            end
          end
        end
        if line_reads = record.line_reads_by_filename[edit.filename]?
          line_reads.each do |line_number|
            if edit.replaced_line?(line_number) || edit.line_shift.offset_at(line_number) != 0
              raise InferReuse::Refusal.new("a macro depended on line numbers in #{edit.filename}")
            end
          end
        end
      end

      list_of_changed_defs = list_of_edits.flat_map(&.list_of_changed_defs)
      return 0_u32 if list_of_changed_defs.empty?

      edited_filenames = list_of_edits.map(&.filename).to_set
      defs_by_location = collect_defs_by_location(kept, edited_filenames)
      missing_names_by_key = {} of {String, Int32, Int32} => String
      list_of_changed_defs.each do |changed|
        key = {changed.filename, changed.old_line, changed.old_column}
        missing_names_by_key[key] = changed.old_def.name unless defs_by_location.has_key?(key)
      end
      unless missing_names_by_key.empty?
        defs_by_location.merge!(find_defs_in_types(program, missing_names_by_key))
      end

      types_before = program.after_inference_types.size.to_u32
      generic_instances_before = program.generic_instance_count.to_u32
      class_var_initializers_before = program.class_var_initializers.size.to_u32

      list_of_retypes = list_of_changed_defs.map do |changed|
        key = {changed.filename, changed.old_line, changed.old_column}
        program_def = defs_by_location[key]?
        unless program_def
          raise InferReuse::Refusal.new("could not locate method '#{changed.old_def.name}' at #{changed.filename}:#{changed.old_line}")
        end
        unless program_def.name == changed.new_def.name
          raise InferReuse::Refusal.new("method name changed at #{changed.filename}:#{changed.old_line}")
        end
        check_method_eligible(program_def, changed)
        {program_def, changed}
      end

      name_by_def_id = {} of UInt64 => String
      list_of_retypes.each { |(program_def, _)| name_by_def_id[program_def.object_id] = program_def.name }
      instances_by_def_id = collect_instances_by_def_id(program, name_by_def_id)

      new_typed_defs = program.infer_reuse_new_typed_defs = [] of Def
      retyped_instances = 0_u32

      begin
        list_of_retypes.each do |(program_def, changed)|
          normalized_node = program.normalize(changed.new_def.clone)
          unless normalized_node.is_a?(Def)
            raise InferReuse::Refusal.new("normalized node for '#{program_def.name}' is not a Def")
          end
          program_def.body = normalized_node.body
        end
        # Inference can instantiate another edited method for the first
        # time. Publish all bodies first so those instances are born current.
        # Only instances from the old graph need explicit replacement.
        list_of_retypes.each do |(program_def, _)|
          if list_of_instances = instances_by_def_id[program_def.object_id]?
            list_of_instances.each do |(container, instance_key, old_typed_def)|
              retype_instance(program, program_def, container, instance_key, old_typed_def, simple)
              retyped_instances += 1_u32
            end
          end
        end
      ensure
        program.infer_reuse_new_typed_defs = nil
        program.infer_reuse_replaced_def_ids.clear
      end

      if list_of_retypes.any? { |(program_def, _)| generic_owner?(program_def.owner) } &&
         program.generic_instance_count != generic_instances_before
        raise InferReuse::Refusal.new("re-typing instantiated new generic types")
      end

      unless program.class_var_initializers.size == class_var_initializers_before
        raise InferReuse::Refusal.new("re-typing added class variable initializers")
      end

      finish_new_types(program, types_before)
      fix_missing_types(program, new_typed_defs)
      RecursiveStructChecker.new(program).run

      unless program.warnings.infos.empty?
        raise InferReuse::Refusal.new("re-typing produced warnings")
      end

      if record.list_of_def_body_reads.size != read_count
        kept.body_reads_by_filename.clear
        kept.body_reads_by_filename.merge!(index_body_reads(record))
      end
      retyped_instances
    end

    private def check_method_eligible(program_def : Def, changed : InferReuse::FileEdit::ChangedDef) : Nil
      owner = program_def.owner
      raise InferReuse::Refusal.new("method belongs to a generic instance") if owner.is_a?(GenericInstanceType)
      raise InferReuse::Refusal.new("method is an initializer or finalizer") if program_def.name.in?("initialize", "new", "finalize")
      if program_def.block_arg || program_def.block_arity || program_def.uses_block_arg?
        raise InferReuse::Refusal.new("method takes or yields to a block")
      end
      if program_def.splat_index || program_def.double_splat || program_def.free_vars || program_def.args.any?(&.default_value)
        raise InferReuse::Refusal.new("method has default values, splats, or free type variables")
      end
      raise InferReuse::Refusal.new("method is generated by a macro") if program_def.macro_def?
      if program_def.assigns_special_var? || changed.new_def.assigns_special_var?
        raise InferReuse::Refusal.new("method assigns a special variable")
      end
      if program_def.is_a?(External) || program_def.body.is_a?(Primitive)
        raise InferReuse::Refusal.new("method is a primitive or external C binding")
      end

      old_visitor = MethodBodyEligibilityVisitor.new
      changed.old_def.body.accept(old_visitor)
      new_visitor = MethodBodyEligibilityVisitor.new
      changed.new_def.body.accept(new_visitor)
      same_ivar_assignments = old_visitor.list_of_instance_var_assignments.sort == new_visitor.list_of_instance_var_assignments.sort

      {program_def.body, changed.old_def.body, changed.new_def.body}.each do |body|
        visitor = MethodBodyEligibilityVisitor.new(allows_instance_var_assignments: same_ivar_assignments)
        body.accept(visitor)
        if reason = visitor.refusal_reason
          raise InferReuse::Refusal.new("method '#{program_def.name}' #{reason}")
        end
      end
    end

    private def collect_defs_by_location(
      kept : KeptState,
      filenames : Set(String),
    ) : Hash({String, Int32, Int32}, Def)
      defs_by_location = {} of {String, Int32, Int32} => Def
      visited = Set(UInt64).new
      walk_ast_for_defs(kept.root_node, filenames, visited, defs_by_location)
      defs_by_location
    end

    private def walk_ast_for_defs(
      node : ASTNode,
      filenames : Set(String),
      visited : Set(UInt64),
      result : Hash({String, Int32, Int32}, Def),
    ) : Nil
      return unless visited.add?(node.object_id)

      if node.is_a?(Expressions)
        node.expressions.each { |child| walk_ast_for_defs(child, filenames, visited, result) }
      elsif node.is_a?(FileNode)
        walk_ast_for_defs(node.node, filenames, visited, result) if filenames.includes?(node.filename)
      elsif node.is_a?(Require)
        if expanded = node.expanded
          walk_ast_for_defs(expanded, filenames, visited, result)
        end
      elsif node.is_a?(ClassDef)
        walk_ast_for_defs(node.body, filenames, visited, result)
      elsif node.is_a?(ModuleDef)
        walk_ast_for_defs(node.body, filenames, visited, result)
      elsif node.is_a?(VisibilityModifier)
        walk_ast_for_defs(node.exp, filenames, visited, result)
      elsif node.is_a?(Def)
        if location = node.location
          loc_file = location.filename
          if loc_file.is_a?(String) && filenames.includes?(loc_file)
            result[{loc_file, location.line_number, location.column_number}] = node
          end
        end
      end
    end

    private def find_defs_in_types(
      program : Program,
      missing_names_by_key : Hash({String, Int32, Int32}, String),
    ) : Hash({String, Int32, Int32}, Def)
      found_by_key = {} of {String, Int32, Int32} => Def
      target_names = missing_names_by_key.values.to_set
      visited = Set(UInt64).new
      roots = [program] of Type
      program.file_modules.each_value { |file_module| roots << file_module }
      roots.each do |root|
        each_type(root, visited) do |type|
          next if found_by_key.size == missing_names_by_key.size
          if defs = type.defs
            target_names.each do |method_name|
              if overloads = defs[method_name]?
                overloads.each do |overload|
                  if def_location = overload.def.location
                    loc_file = def_location.filename
                    if loc_file.is_a?(String)
                      key = {loc_file, def_location.line_number, def_location.column_number}
                      if missing_names_by_key[key]? == method_name
                        found_by_key[key] ||= overload.def
                      end
                    end
                  end
                end
              end
            end
          end
        end
      end
      found_by_key
    end

    private def collect_instances_by_def_id(
      program : Program,
      name_by_def_id : Hash(UInt64, String),
    ) : Hash(UInt64, Array({DefInstanceContainer, DefInstanceKey, Def}))
      results_by_id = {} of UInt64 => Array({DefInstanceContainer, DefInstanceKey, Def})
      return results_by_id if name_by_def_id.empty?

      visited = Set(UInt64).new
      roots = [program] of Type
      program.file_modules.each_value { |file_module| roots << file_module }
      roots.each do |root|
        each_type(root, visited) do |type|
          next unless type.is_a?(DefInstanceContainer)
          if def_instances = type.def_instances?
            def_instances.each do |instance_key, typed_def|
              if name_by_def_id.has_key?(instance_key.def_object_id)
                list_of_entries = results_by_id[instance_key.def_object_id] ||= [] of {DefInstanceContainer, DefInstanceKey, Def}
                list_of_entries << {type, instance_key, typed_def}
              end
            end
          end
          if block_instances = type.block_def_instances?
            block_instances.each_key do |instance_key|
              if method_name = name_by_def_id[instance_key.def_object_id]?
                raise InferReuse::Refusal.new("method '#{method_name}' has block instances")
              end
            end
          end
        end
      end
      results_by_id
    end

    private def each_type(type : Type, visited : Set(UInt64), &block : Type ->) : Nil
      return unless visited.add?(type.object_id)

      yield type
      if type.is_a?(GenericType)
        type.each_instantiated_type { |instance| each_type(instance, visited, &block) }
      end
      if nested_types = type.types?
        nested_types.each_value { |nested| each_type(nested, visited, &block) }
      end
      each_type(type.metaclass, visited, &block) unless type.metaclass?
      if virtual_type = type.existing_virtual_type
        each_type(virtual_type, visited, &block)
      end
    end

    private def retype_instance(
      program : Program,
      program_def : Def,
      container : DefInstanceContainer,
      instance_key : DefInstanceKey,
      old_typed_def : Def,
      simple : Bool,
    ) : Nil
      raise InferReuse::Refusal.new("method '#{program_def.name}' uses named arguments") if instance_key.named_args
      raise InferReuse::Refusal.new("method '#{program_def.name}' uses a block type") if instance_key.block_type
      if erased_instance?(program, old_typed_def.owner)
        raise InferReuse::Refusal.new("method '#{program_def.name}' belongs to a type-erased generic instance")
      end

      list_of_callers = [] of Call
      old_typed_def.each_observer do |observer|
        target_defs = observer.is_a?(Call) ? observer.target_defs : nil
        unless observer.is_a?(Call) && target_defs && target_defs.any?(&.same?(old_typed_def))
          raise InferReuse::Refusal.new("method '#{program_def.name}' is observed by #{observer.class.name}")
        end
        list_of_callers << observer
      end
      first_caller = list_of_callers.first?
      unless first_caller
        raise InferReuse::Refusal.new("method '#{program_def.name}' has no callers")
      end

      arg_types = instance_key.arg_types
      self_type = nil
      if arg_types.size == program_def.args.size + 1
        self_type = arg_types.first
        arg_types = arg_types[1..]
      elsif arg_types.size != program_def.args.size
        raise InferReuse::Refusal.new("method '#{program_def.name}' argument count changed")
      end

      match_owner = old_typed_def.owner
      lookup_self_type = self_type || match_owner
      context = MatchContext.new(match_owner, program_def.owner)
      match = Match.new(program_def, arg_types, context)

      typed_def, typed_def_args = first_caller.prepare_typed_def_with_args(
        program_def,
        match_owner,
        lookup_self_type,
        arg_types,
        nil,
        nil,
      )
      typed_def.type_once = old_typed_def.type_once?
      container.add_def_instance(instance_key, typed_def)
      if typed_def_return_type = typed_def.return_type
        first_caller.check_return_type(typed_def, typed_def_return_type, match, match_owner)
      end

      visitor = MainVisitor.new(program, typed_def_args, typed_def)
      visitor.match_context = context
      visitor.untyped_def = program_def
      visitor.call = first_caller
      visitor.scope = lookup_self_type
      visitor.path_lookup = context.defining_type
      # Preserve the instantiation frame just as Call#instantiate does.
      first_caller.bubbling_exception { typed_def.body.accept(visitor) }
      visitor.release_inference_state if program.release_inference_state?

      program.cleanup_transformer.transform_typed_def(typed_def)

      unless typed_def.type?.same?(old_typed_def.type?)
        raise InferReuse::Refusal.new("method '#{program_def.name}' return type changed from #{old_typed_def.type?} to #{typed_def.type?}")
      end
      unless typed_def.raises? == old_typed_def.raises? &&
             typed_def.closure? == old_typed_def.closure? &&
             typed_def.self_closured? == old_typed_def.self_closured? &&
             typed_def.captured_block? == old_typed_def.captured_block?
        raise InferReuse::Refusal.new("method '#{program_def.name}' closure or raises flags changed")
      end
      if typed_def.special_vars
        raise InferReuse::Refusal.new("method '#{program_def.name}' assigns a special variable")
      end

      if simple
        old_body = old_typed_def.body
        new_body = typed_def.body
        if old_body.is_a?(Call) && new_body.is_a?(Call)
          unless old_body.args.first?.try(&.type?).same?(program.int32) &&
                 new_body.args.first?.try(&.type?).same?(program.int32)
            raise LostCallee.new
          end
        elsif !old_body.is_a?(NumberLiteral) || !new_body.is_a?(NumberLiteral)
          raise LostCallee.new
        end
      end

      list_of_callers.each(&.retarget(old_typed_def, typed_def))
      program.cleanup_transformer.forget_replaced_def(old_typed_def)
      detach_replaced_def_calls(old_typed_def, typed_def, simple)
      if collected_defs = program.infer_reuse_new_typed_defs
        collected_defs << typed_def
      end
    end

    private class LostCallee < Exception
    end

    private class SurvivingCallVisitor < Visitor
      def initialize(@retired_targets : Set(UInt64), @simple : Bool)
      end

      def visit(node : ASTNode) : Bool
        true
      end

      def visit(node : Call) : Bool
        node.each_target_def do |target|
          found = @retired_targets.delete(target.object_id)
          raise LostCallee.new if @simple && !found
        end
        true
      end
    end

    private class ReplacedCallDetachVisitor < Visitor
      getter retired_targets = Set(UInt64).new

      def visit(node : ASTNode) : Bool
        unless node.dependencies.empty?
          node.unbind_from(node.dependencies.to_a)
        end
        true
      end

      def visit(node : Call) : Bool
        if notifier = node.subclass_notifier
          if notifier.is_a?(SubclassObservable)
            notifier.remove_subclass_observer(node)
          end
          node.subclass_notifier = nil
        end
        node.each_target_def do |callee|
          @retired_targets << callee.object_id
          callee.remove_observer(node)
        end
        unless node.dependencies.empty?
          node.unbind_from(node.dependencies.to_a)
        end
        true
      end
    end

    private def detach_replaced_def_calls(old_typed_def : Def, replacement : Def, simple : Bool) : Nil
      detach = ReplacedCallDetachVisitor.new
      old_typed_def.body.accept(detach)
      retired_targets = detach.retired_targets
      replacement.body.accept(SurvivingCallVisitor.new(retired_targets, simple))
      raise LostCallee.new unless retired_targets.empty?
    end

    private def generic_owner?(owner : Type) : Bool
      owner.is_a?(GenericType) || (owner.metaclass? && owner.instance_type.is_a?(GenericType))
    end

    private def erased_instance?(program : Program, type : Type) : Bool
      checked_type = type.metaclass? ? type.instance_type : type
      checked_type.is_a?(GenericClassInstanceType) && program.erased_type_vars_by_instance.has_key?(checked_type.object_id)
    end

    private def finish_new_types(program : Program, types_before : UInt32) : Nil
      transformer = program.cleanup_transformer
      program.after_inference_types.each_with_index do |type, index|
        next if index < types_before
        program.cleanup_type(type, transformer)
      end
    end

    private def fix_missing_types(program : Program, new_typed_defs : Array(Def)) : Nil
      return if new_typed_defs.empty?
      fixer = FixMissingTypes.new(program, only: Set(Def).new.compare_by_identity.concat(new_typed_defs))
      new_typed_defs.each { |typed_def| fixer.fix_typed_def(typed_def) }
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
