require "json"

module Crystal
  # Serialized proof of the sequence acquired by the resolver. Count before
  # copying into the program, preserving duplicates and lookup origins.
  class LookupEvidence
    include JSON::Serializable

    getter count : UInt32
    getter list_of_digests : Array(String)

    def initialize
      @count = 0_u32
      @list_of_digests = [] of String
    end

    # Records the original resolver tuple before the program retains its copy.
    def observe(query : Program::RecordedRequire) : Nil
      @count += 1_u32
      @list_of_digests << IncrementalCache.content_hash(query.to_json)
    end

    # Compares both occurrence order and contents, including repeated lookups.
    def matches?(queries : Array(Program::RecordedRequire)) : Bool
      return false unless @count == queries.size && @count == @list_of_digests.size
      queries.each_with_index do |query, index|
        return false unless @list_of_digests[index] == IncrementalCache.content_hash(query.to_json)
      end
      true
    end
  end

  # Each expansion supplies one witness. A repeated key may share its
  # value with an earlier event, but cannot erase that event or change it.
  class DirectMacroEvidence
    include JSON::Serializable

    enum Kind
      Read
      Check
      Environment
      Command
    end

    record Observation, kind : Kind, key : String, digest : String do
      include JSON::Serializable
    end

    getter count : UInt32
    getter list_of_events : Array(Observation)
    getter environment : Hash(String, String?)
    getter commands : Hash(String, String)

    def initialize
      @count = 0_u32
      @list_of_events = [] of Observation
      @environment = {} of String => String?
      @commands = {} of String => String
    end

    # Records one expansion before inserting into a shared value map.
    def observe(kind : Kind, key : String, value : String?) : Nil
      @count += 1_u32
      @list_of_events << Observation.new(kind, key, digest(kind, key, value))
    end

    # Stores the digest of the value observed by the macro, preserving absence.
    def record_environment(key : String, value : String?) : Nil
      hash = value.try { |text| IncrementalCache.content_hash(text) }
      observe(Kind::Environment, key, hash)
      @environment[key] = hash
    end

    # Records the output of each successful command invocation in order.
    def record_command(command : String, output : String) : Nil
      hash = IncrementalCache.content_hash(output)
      observe(Kind::Command, command, hash)
      @commands[command] = hash
    end

    private def digest(kind : Kind, key : String, value : String?) : String
      IncrementalCache.content_hash({kind, key, value}.to_json)
    end

    # Checks each witness against its value and rejects unobserved values.
    def reason_incomplete(reads : Hash(String, String?), checks : Hash(String, Bool)) : String?
      return "direct observation count differs" unless @list_of_events.size == @count
      keys = Set({Kind, String}).new
      @list_of_events.each do |event|
        key = event.key
        keys << {event.kind, key}
        value = case event.kind
                when .read?
                  return "missing macro read" unless reads.has_key?(key)
                  reads[key]
                when .check?
                  return "missing macro check" unless checks.has_key?(key)
                  checks[key].to_s
                when .environment?
                  return "missing macro environment" unless @environment.has_key?(key)
                  @environment[key]
                when .command?
                  @commands[key]? || return "missing macro command"
                else
                  return "unknown macro observation"
                end
        return "macro observations disagree" unless digest(event.kind, key, value) == event.digest
      end
      unless keys.size == reads.size.to_u64 + checks.size + @environment.size + @commands.size
        return "unwitnessed macro value"
      end
      nil
    end

    # The prelude asks the trusted host toolchain for the installed GC
    # version (gc/boehm.cr). All other commands require current-source
    # expansion or an exact, single-use application command prefix.
    GC_VERSION_PROBES = {
      %(pkg-config bdw-gc --silence-errors --modversion || printf "0.0.0"),
      %(pkg-config bdw-gc-threaded --silence-errors --modversion || printf "0.0.0"),
      %(pkg-config "bdw-gc" --silence-errors --modversion || printf "0.0.0"),
      %(pkg-config "bdw-gc-threaded" --silence-errors --modversion || printf "0.0.0"),
    }

    # Compares observed environment values and, on reuse, every command result.
    def reason_changed(replay_commands : Bool, expansions : Array({String, String}) = [] of {String, String}) : String?
      @environment.each do |key, hash|
        current = Config.environment_value(key).try { |value| IncrementalCache.content_hash(value) }
        return "macro environment changed" unless current == hash
      end
      return nil unless replay_commands
      # Two invocations can originally agree and later diverge. Replay
      # in acquisition order, even for the same command and output.
      @list_of_events.each do |event|
        next unless event.kind.command?
        command = event.key
        hash = @commands[command]? || return "missing macro command"
        output = `#{command}`
        unless $?.success?
          return "macro command failed"
        end
        expansions << {command, output}
        return "macro command output changed" unless IncrementalCache.content_hash(output) == hash
      end
      nil
    rescue IO::Error | ArgumentError
      "macro observation failed"
    end
  end

  # The content of everything the programs a build's macros ran (`run`) can
  # read, as `InferReuse::ProgramRunInputs` lists it: the sources each
  # program was compiled from, the folder tree of each program, the files and
  # folder trees its arguments name, and the files next to an argument file
  # (a template's layout), together with the listing of every such folder.
  #
  # Each input is observed before each run that can read it
  # (`#observe_run`) and compared again when the build saves its incremental
  # cache (`#reason_changed`). An input that changed in between leaves the
  # cache without a usable record, so the next build compiles again instead
  # of reusing output that other bytes produced. A later build reuses the
  # previous executable only when every recorded hash and listing still
  # matches.
  class MacroProgramInputs
    include JSON::Serializable

    # The listing recorded for a folder that could not be read whole (more
    # than `InferReuse::ChangedFiles::MAXIMUM_ENTRY_COUNT` entries, or a read
    # error). It matches no listing, so a build that depends on such a folder
    # always compiles again.
    UNKNOWN_LISTING = ""

    # Serializes observations: the build server runs macro programs from
    # several fibers at once (`InferReuse::Retyper`). A constant rather than
    # an instance variable, so a type-inference snapshot (`InferPersist`)
    # holds no lock.
    LOCK = Mutex.new

    # Paths left out of every folder listing, with everything below them:
    # the executable the build writes, its debug companions and the cache
    # folder, which change on every build.
    getter list_of_excluded_paths : Array(String)

    # The content hash of every file a macro program can read, observed
    # before each run that can read it.
    getter fingerprint_by_filename : Hash(String, FileFingerprint)

    # The listing hash of every folder whose whole tree a macro program can
    # read (its own folder, a folder argument).
    getter tree_listing_by_folder : Hash(String, String)

    # The listing hash of every folder whose files, but not subfolders, a
    # macro program can read (the folder of an argument file).
    getter flat_listing_by_folder : Hash(String, String)

    # Why the observations cannot certify a build (a source without a
    # recorded content hash), or `nil`.
    @[JSON::Field(emit_null: false)]
    getter unusable_reason : String? = nil

    # The generator itself can expand macros while being compiled. Keep
    # those observations with its executable and with every caller.
    getter inputs_by_program : Hash(String, MacroProgramInputs)
    getter macro_read_files : Hash(String, String?)
    getter macro_file_checks : Hash(String, Bool)
    getter list_of_glob_requires : Array(Program::GlobRequire)
    getter list_of_requires : Array(Program::RecordedRequire)
    getter list_of_generator_queries : Array(Program::RecordedRequire)
    getter source_filenames_by_program : Hash(String, Array(String))
    getter lookup_evidence : LookupEvidence
    getter selection_evidence : LookupEvidence
    getter direct_evidence : DirectMacroEvidence
    getter macro_program_runs : Array(Program::MacroProgramRun)
    getter run_count : UInt32
    getter list_of_execution_digests : Array(String)
    getter working_directory : String

    # Copies a host compiler's observations before it compiles another tool.
    def record_compilation(host : Compiler, program : Program) : Nil
      @macro_read_files = host.macro_read_files.dup
      @macro_file_checks = host.macro_file_checks.dup
      @list_of_glob_requires = program.list_of_glob_requires.dup
      @list_of_requires = program.recorded_requires.dup
      @list_of_generator_queries = program.list_of_generator_queries.dup
      @lookup_evidence = program.lookup_evidence
      @selection_evidence = program.selection_evidence
      @direct_evidence = host.direct_evidence
      if program.macro_program_inputs && program.list_of_macro_program_runs.tally != @macro_program_runs.tally
        @unusable_reason ||= "macro run inventory differs from executions"
      end
    end

    # Keeps the path the operating system opens. On POSIX, walking up from
    # a symbolic link visits the target's parent. Lexically removing both
    # components can select an unrelated file, even for an absent input.
    def self.input_path(filename : String, working_directory : String) : String
      return filename if filename.empty?
      {% if flag?(:unix) %}
        return filename if ::Path.new(filename).absolute?
        File.join(working_directory, filename)
      {% else %}
        File.expand_path(filename, working_directory)
      {% end %}
    end

    # Checks direct macro observations for both the main and host compilers.
    def self.reason_files_changed(program : Program, glob_requires : Array(Program::GlobRequire),
                                  macro_read_files : Hash(String, String?), macro_file_checks : Hash(String, Bool)) : String?
      glob_requires.each do |glob_require|
        list_of_found_filenames = begin
          program.find_in_path(glob_require.filename, glob_require.relative_to)
        rescue CrystalPath::NotFoundError
          nil
        end
        unless list_of_found_filenames == glob_require.list_of_found_filenames
          return "require \"#{glob_require.filename}\" in #{glob_require.relative_to} finds other files"
        end
      end

      unless macro_read_files.empty?
        hash_buffer = Bytes.new(IncrementalCache::HASH_BUFFER_SIZE)
        macro_read_files.each do |filename, expected_hash|
          if expected_hash.nil?
            return "macro read_file? input #{filename} now exists" if File.exists?(filename)
          else
            input_info = File.info?(filename)
            return "macro read_file input #{filename} is missing" unless input_info && input_info.file?
            return "macro read_file input #{filename} changed" unless IncrementalCache.hash_file(filename, hash_buffer) == expected_hash
          end
        rescue ex : IO::Error
          return "macro read_file input #{filename} could not be read: #{ex.message}"
        end
      end

      macro_file_checks.each do |filename, existed|
        exists = begin
          File.exists?(filename)
        rescue ex : IO::Error
          return "macro file_exists? input #{filename} could not be checked: #{ex.message}"
        end
        return "macro file_exists? input #{filename} changed" unless exists == existed
      end

      nil
    end

    MAXIMUM_ENTRY_COUNT = InferReuse::ChangedFiles::MAXIMUM_ENTRY_COUNT.to_u32

    # A smaller walk budget can exercise the boundary on a small tree.
    # Cache data can never raise the limit used for validation.
    @[JSON::Field(ignore: true)]
    @maximum_entry_count = MAXIMUM_ENTRY_COUNT

    # Excludes the given output and cache subtrees from file observations.
    # Each directory walk shares its limit across descendants. A limit above
    # MAXIMUM_ENTRY_COUNT raises ArgumentError before any directory is read.
    def initialize(@list_of_excluded_paths : Array(String), *, @maximum_entry_count : UInt32 = MAXIMUM_ENTRY_COUNT)
      raise ArgumentError.new("Macro folder limit exceeds #{MAXIMUM_ENTRY_COUNT}") if @maximum_entry_count > MAXIMUM_ENTRY_COUNT
      # Fresh observations start empty. Decoding instead requires every
      # field so a lost collection cannot masquerade as an empty one.
      @fingerprint_by_filename = {} of String => FileFingerprint
      @tree_listing_by_folder = {} of String => String
      @flat_listing_by_folder = {} of String => String
      @inputs_by_program = {} of String => MacroProgramInputs
      @macro_read_files = {} of String => String?
      @macro_file_checks = {} of String => Bool
      @list_of_glob_requires = [] of Program::GlobRequire
      @list_of_requires = [] of Program::RecordedRequire
      @list_of_generator_queries = [] of Program::RecordedRequire
      @source_filenames_by_program = {} of String => Array(String)
      @lookup_evidence = LookupEvidence.new
      @selection_evidence = LookupEvidence.new
      @direct_evidence = DirectMacroEvidence.new
      @run_count = 0_u32
      @macro_program_runs = [] of Program::MacroProgramRun
      @list_of_execution_digests = [] of String
      @working_directory = Dir.current
    end

    # A run replay replaces only the generator subtrees. Direct reads,
    # selections and their acquisition witnesses still belong to the
    # retained program and must survive into the next server generation.
    def clear(*, preserve_compilation : Bool = false) : Nil
      LOCK.synchronize do
        unless preserve_compilation
          @macro_read_files.clear
          @macro_file_checks.clear
          @list_of_glob_requires.clear
          @list_of_requires.clear
          @list_of_generator_queries.clear
          @lookup_evidence = LookupEvidence.new
          @selection_evidence = LookupEvidence.new
          @direct_evidence = DirectMacroEvidence.new
        end
        @run_count = 0_u32
        @macro_program_runs.clear
        @list_of_execution_digests.clear
        @source_filenames_by_program.clear
        @inputs_by_program.clear
        @fingerprint_by_filename.clear
        @tree_listing_by_folder.clear
        @flat_listing_by_folder.clear
        @unusable_reason = nil
      end
    end

    # Records the inputs of a run of the macro program *program_filename*
    # with *list_of_arguments*, before the program runs: the sources it was
    # compiled from (*list_of_sources*, with the content hashes the
    # compilation read; `nil` when it did not record them), its folder tree,
    # every file and folder tree an argument names, and the files next to an
    # argument file. Relative names are relative to *working_directory*.
    # A conflicting observation permanently disqualifies this build, even
    # when the next run restores the first version before the cache is saved.
    def observe_run(program_filename : String, list_of_arguments : Array(String), working_directory : String,
                    list_of_sources : Array(Program::RequireWithTimestamp)?, compile_inputs : MacroProgramInputs? = nil) : Nil
      LOCK.synchronize do
        buffer = Bytes.new(IncrementalCache::HASH_BUFFER_SIZE)
        @working_directory = working_directory if @run_count == 0
        @unusable_reason ||= "macro working directory changed" unless @working_directory == working_directory
        @run_count += 1_u32
        @list_of_execution_digests << IncrementalCache.content_hash({program_filename, list_of_arguments}.to_json)
        @macro_program_runs << Program::MacroProgramRun.new(program_filename, list_of_arguments.dup)
        observe_sources(program_filename, list_of_sources)
        if previous = @inputs_by_program[program_filename]?
          # The in-memory cache supplies the same manifest for every run.
          unless compile_inputs && previous.same?(compile_inputs)
            @unusable_reason ||= "the compilation of macro program #{program_filename} changed between runs"
          end
        elsif compile_inputs
          @inputs_by_program[program_filename] = compile_inputs
        else
          @unusable_reason ||= "missing compilation inputs for #{program_filename}"
        end

        program_path = MacroProgramInputs.input_path(program_filename, working_directory)
        observe_folder(File.dirname(program_path), true, buffer)
        list_of_arguments.each do |argument|
          # Path.new rejects NUL before File.info? can inspect the path.
          next if argument.includes?('\0')
          path = argument.empty? ? working_directory : MacroProgramInputs.input_path(argument, working_directory)
          observe_argument(path, buffer)
        end
      end
    end

    # Reconstructs all required paths from the queries themselves.
    def required_sources(roots : Array(String)) : Set(String)
      files = roots.to_set
      @list_of_requires.each { |query| files.concat(query.list_of_found_filenames) }
      files
    end

    # Structure is checked independently of the outer transport checksum.
    def reason_incomplete : String?
      return @unusable_reason if @unusable_reason
      return "require observations differ" unless @lookup_evidence.matches?(@list_of_requires)
      return "selection observations differ" unless @selection_evidence.matches?(@list_of_generator_queries)
      if reason = @direct_evidence.reason_incomplete(@macro_read_files, @macro_file_checks)
        return reason
      end
      unless @run_count == @macro_program_runs.size && @run_count == @list_of_execution_digests.size
        return "macro run count differs"
      end
      tools = Set(String).new
      @macro_program_runs.each_with_index do |run, index|
        return "macro invocation differs" unless @list_of_execution_digests[index] == IncrementalCache.content_hash({run.filename, run.list_of_arguments}.to_json)
        tools << run.filename
        folder = File.dirname(MacroProgramInputs.input_path(run.filename, @working_directory))
        return "missing program directory" unless @tree_listing_by_folder.has_key?(folder)
        run.list_of_arguments.each do |argument|
          next if argument.includes?('\0')
          path = argument.empty? ? @working_directory : MacroProgramInputs.input_path(argument, @working_directory)
          covered = if File.info?(path).try(&.directory?)
                      @tree_listing_by_folder.has_key?(path)
                    else
                      @flat_listing_by_folder.has_key?(File.dirname(path))
                    end
          return "missing argument directory" unless covered
        rescue ex : File::Error
          return "unknown argument directory" unless ex.os_error == Errno::ENAMETOOLONG
        end
      end
      @list_of_generator_queries.each do |query|
        selected = query.list_of_found_filenames
        return "unmatched generator query" unless selected.size == 1 && tools.includes?(selected.first)
      end
      unless tools == @source_filenames_by_program.keys.to_set && tools == @inputs_by_program.keys.to_set
        return "incomplete macro program evidence"
      end
      @source_filenames_by_program.each do |tool, filenames|
        required = @inputs_by_program[tool].required_sources([tool])
        unless required.size == filenames.size && required == filenames.to_set && filenames.all? { |path| @fingerprint_by_filename.has_key?(path) }
          return "incomplete generator sources for #{tool}"
        end
      end
      nil
    end

    # Returns the reason an observed input changed. Generators open files
    # from disk even when a caller supplies source text with the same name.
    def reason_changed(n_threads : UInt32 = 1_u32, program : Program? = nil, *, replay_commands : Bool = true, direct_checked : Bool = false) : String?
      if reason = reason_incomplete
        return reason
      end
      unless direct_checked
        # A retained generator never executes shell commands from its old
        # manifest. Its compiler expands the current source in source order.
        return "macro commands require fresh expansion" if replay_commands && @direct_evidence.commands.any? { |key, _| !DirectMacroEvidence::GC_VERSION_PROBES.includes?(key) }
        if reason = @direct_evidence.reason_changed(false)
          return reason
        end
      end
      # Validation runs after the workers have joined. A nested generator
      # has its own observations, so validation never holds the writer lock.
      if program
        (@list_of_requires + @list_of_generator_queries).each do |dependency|
          resolved = program.find_in_path(dependency.filename, dependency.relative_to) || [] of String
          unless resolved == dependency.list_of_found_filenames
            return "generator require #{dependency.filename} resolves to different files"
          end
        rescue CrystalPath::NotFoundError
          return "generator require #{dependency.filename} is missing"
        end
        if reason = MacroProgramInputs.reason_files_changed(program, @list_of_glob_requires, @macro_read_files, @macro_file_checks)
          return reason
        end
      elsif !@list_of_generator_queries.empty? || !@list_of_requires.empty? || !@list_of_glob_requires.empty? || !@macro_read_files.empty? || !@macro_file_checks.empty?
        return "the program for checking macro reads is missing"
      end
      @inputs_by_program.each_value do |inputs|
        if reason = inputs.reason_changed(n_threads, program, replay_commands: replay_commands)
          return reason
        end
      end
      @tree_listing_by_folder.each do |folder, listing_hash|
        unless listing_matches?(folder, true, listing_hash)
          return "the files under #{folder}, which a macro program can read, changed"
        end
      end
      @flat_listing_by_folder.each do |folder, listing_hash|
        unless listing_matches?(folder, false, listing_hash)
          return "the files in #{folder}, which a macro program can read, changed"
        end
      end
      if !@fingerprint_by_filename.empty? &&
         IncrementalCache.any_file_changed?(@fingerprint_by_filename, n_threads: n_threads)
        return "a file a macro program can read changed"
      end
      nil
    end

    private def listing_matches?(folder : String, recursive : Bool, digest : String) : Bool
      return false if digest == UNKNOWN_LISTING
      listing = MacroProgramInputs.read_listing(folder, recursive, @list_of_excluded_paths) || return false
      listing[0] == digest && listing[1].all? { |path| @fingerprint_by_filename.has_key?(path) }
    end

    private def observe_sources(program_filename : String, list_of_sources : Array(Program::RequireWithTimestamp)?) : Nil
      unless list_of_sources
        @unusable_reason ||= "the sources of macro program #{program_filename} have no recorded content hashes"
        return
      end

      previous_sources = @source_filenames_by_program[program_filename]?
      filenames = previous_sources || [] of String
      found_program = false
      list_of_sources.each_with_index do |source, index|
        found_program = true if source.filename == program_filename
        if previous_sources
          if previous_sources[index]? != source.filename
            @unusable_reason ||= "the source list of macro program #{program_filename} changed"
          end
        else
          filenames << source.filename
        end
        content_hash = source.content_hash
        byte_size = source.byte_size
        unless content_hash && byte_size
          @unusable_reason ||= "the source #{source.filename} of macro program #{program_filename} has no recorded content hash"
          next
        end
        if previous = @fingerprint_by_filename[source.filename]?
          if previous.content_hash != content_hash || previous.byte_size != byte_size
            @unusable_reason ||= "two macro programs observed different versions of #{source.filename}"
          end
          next
        end

        @fingerprint_by_filename[source.filename] = FileFingerprint.new(
          filename: source.filename,
          mtime_epoch: source.epoch * 1000,
          content_hash: content_hash,
          byte_size: byte_size.to_u64,
        )
      end
      unless found_program && filenames.size == list_of_sources.size
        @unusable_reason ||= "the sources of macro program #{program_filename} have no recorded content hashes"
      end
      @source_filenames_by_program[program_filename] = filenames
    end

    # An argument that names a folder makes its whole tree an input; any
    # other argument makes the file it names (when there is one) and the
    # files beside it inputs. An argument no file name can take (a NUL byte,
    # a name longer than the system allows) names nothing a program can
    # open. Any other failure to inspect the path leaves the observations
    # unusable.
    private def observe_argument(path : String, buffer : Bytes) : Nil
      if File.info?(path).try(&.directory?)
        observe_folder(path, true, buffer)
      else
        observe_folder(File.dirname(path), false, buffer)
      end
    rescue ex : File::Error
      unless ex.os_error == Errno::ENAMETOOLONG
        @unusable_reason ||= "the macro program argument #{path} could not be inspected: #{ex.message}"
      end
    end

    # A file that does not exist is recorded by the listing of its folder,
    # which every argument file adds. A file that exists but cannot be read
    # gets a fingerprint that matches nothing.
    private def observe_file(path : String, buffer : Bytes) : Nil
      return if MacroProgramInputs.excluded?(path, @list_of_excluded_paths)

      # A listed file that vanished or changed kind cannot be omitted.
      unless File.info(path).file?
        @unusable_reason ||= "a listed macro input changed kind: #{path}"
        return
      end

      current = IncrementalCache.fingerprint(path, buffer)
      if previous = @fingerprint_by_filename[path]?
        if previous.content_hash != current.content_hash || previous.byte_size != current.byte_size
          @unusable_reason ||= "macro runs observed different contents of #{path}"
        end
      else
        @fingerprint_by_filename[path] = current
      end
    rescue IO::Error | ArgumentError
      @fingerprint_by_filename[path] = FileFingerprint.new(filename: path, mtime_epoch: 0_i64, content_hash: "", byte_size: 0_u64)
    end

    private def observe_folder(folder : String, recursive : Bool, buffer : Bytes) : Nil
      listings = recursive ? @tree_listing_by_folder : @flat_listing_by_folder
      if listing = MacroProgramInputs.read_listing(folder, recursive, @list_of_excluded_paths, @maximum_entry_count)
        listing_hash, list_of_files = listing
        if previous = listings[folder]?
          if previous != listing_hash
            @unusable_reason ||= "macro runs observed different listings of #{folder}"
          end
        else
          listings[folder] = listing_hash
        end
        list_of_files.each { |path| observe_file(path, buffer) }
      else
        listings[folder] = UNKNOWN_LISTING
      end
    end

    # Whether *path* is one of *list_of_excluded_paths* or lies below one.
    def self.excluded?(path : String, list_of_excluded_paths : Array(String)) : Bool
      list_of_excluded_paths.any? do |excluded_path|
        path == excluded_path || path.starts_with?(excluded_path.ends_with?(File::SEPARATOR) ? excluded_path : "#{excluded_path}#{File::SEPARATOR}")
      end
    end

    # The listing hash of *folder* and the regular files in it (in its whole
    # tree when *recursive*), leaving out only *list_of_excluded_paths*, or `nil` when the folder cannot be read whole.
    # A missing folder has a listing of its own, so creating it, or a file in
    # it, changes the listing. The listing names every entry with its kind
    # (and a symbolic link with its target), so a file added, removed,
    # renamed or replaced by another kind of entry changes it; the content of
    # each regular file is compared through its own fingerprint.
    def self.read_listing(folder : String, recursive : Bool, list_of_excluded_paths : Array(String),
                          maximum_entry_count : UInt32 = MAXIMUM_ENTRY_COUNT) : {String, Array(String)}?
      return nil if maximum_entry_count > MAXIMUM_ENTRY_COUNT
      folder_info = File.info?(folder)
      unless folder_info && folder_info.directory?
        return {IncrementalCache.content_hash(folder_info ? "not a folder" : "no folder"), [] of String}
      end

      # A generator can inspect the directory entry itself. Two symlink
      # targets with identical children still name different inputs.
      walk = FolderWalk.new(recursive, list_of_excluded_paths, maximum_entry_count)
      root = File.info(folder, follow_symlinks: false)
      if root.symlink?
        walk.list_of_entries << "root link #{File.readlink(folder)}"
      elsif !root.directory?
        return nil
      end
      walk.run(folder, "")
      return nil if walk.incomplete?

      walk.list_of_entries.sort!
      {IncrementalCache.content_hash(walk.list_of_entries.join('\0')), walk.list_of_files}
    rescue File::Error | ArgumentError
      nil
    end

    # Walks a folder for `MacroProgramInputs.read_listing`. Symbolic links
    # are listed with their target and not followed into folders; a link to
    # a regular file also counts that file as an input. Unresolved links,
    # directory links and special files make the observation incomplete.
    private class FolderWalk
      getter list_of_entries = [] of String
      getter list_of_files = [] of String
      getter? incomplete = false
      @entry_count = 0_u32

      def initialize(@recursive : Bool, @list_of_excluded_paths : Array(String), @maximum_entry_count : UInt32)
      end

      def run(folder : String, relative_folder : String) : Nil
        Dir.each_child(folder) do |name|
          return if @incomplete

          if @entry_count >= @maximum_entry_count
            @incomplete = true
            return
          end
          @entry_count += 1_u32

          path = File.join(folder, name)
          next if MacroProgramInputs.excluded?(path, @list_of_excluded_paths)

          relative_path = relative_folder.empty? ? name : File.join(relative_folder, name)
          entry_info = File.info?(path, follow_symlinks: false)
          if entry_info.nil?
            @incomplete = true
            return
          elsif entry_info.directory?
            @list_of_entries << "folder #{relative_path}"
            if @recursive
              run(path, relative_path)
            end
          elsif entry_info.file?
            @list_of_entries << "file #{relative_path}"
            @list_of_files << path
          elsif entry_info.symlink?
            @list_of_entries << "link #{relative_path.bytesize}:#{relative_path}#{File.readlink(path)}"
            target_info = File.info?(path)
            if target_info && target_info.file?
              @list_of_files << path
            else
              # A cycle, a dangling link or an unwalked tree has no
              # complete set of file fingerprints.
              @incomplete = true
              return
            end
          else
            @incomplete = true
            return
          end
        end
      end
    end
  end
end
