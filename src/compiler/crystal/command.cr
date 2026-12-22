# Here we process the compiler's command line options and
# execute the relevant commands.
#
# Some commands are implemented in the `commands` directory,
# some in `tools`, some here, and some create a Compiler and
# manipulate it.
#
# Other commands create a `Compiler` and use it to build
# an executable.

require "json"
require "./command/*"
require "./tools/*"

class Crystal::Command
  enum Exit
    # Successful exit
    OK = 0

    # Expected failure
    FAILURE = 1

    # User error (e.g. wrong CLI argument)
    USAGE_ERROR = 1

    # Code error (e.g. invalid source code)
    CODE_ERROR = 1

    # Internal compiler error
    SOFTWARE_ERROR = 1
  end

  USAGE = <<-USAGE
    Usage: crystal [command] [switches] [program file] [--] [arguments]

    Command:
        init                     generate a new project
        build                    build an executable
        clear_cache              clear the compiler cache
        docs                     generate documentation
        env                      print Crystal environment information
        eval                     eval code from args or standard input
        play                     starts Crystal playground server
        run (default)            build and run program
        spec                     build and run specs (in spec directory)
        tool                     run a tool
        watch                    watch files and recompile on changes
        help, --help, -h         show this help
        version, --version, -v   show version

    Run a command followed by --help to see command specific information, ex:
        crystal <command> --help
    USAGE

  COMMANDS_USAGE = <<-USAGE
    Usage: crystal tool [tool] [switches] [program file] [--] [arguments]

    Tool:
        context                  show context for given location
        dependencies             show file dependency tree
        expand                   show macro expansion for given location
        flags                    print all macro `flag?` values
        format                   format project, directories and/or files
        hierarchy                show type hierarchy
        implementations          show implementations for given call in location
        macro_code_coverage      generate a macro code coverage report
        strict                   convert files to strict files from inferred types
        types                    show type of main variables
        unreachable              show methods that are never called
        --help, -h               show this help
    USAGE

  # The help of `--threads` (see `Compiler#n_threads`).
  THREADS_HELP = "Use at most NUM threads (also CRYSTAL_BUILD_THREADS; --threads wins). " \
                 "The limit caps both the worker threads and the partitions: at most NUM threads work, " \
                 "at most NUM modules, object files or release partitions are built at once, " \
                 "and below 16 a release build keeps 8 partitions instead of a machine's 16. " \
                 "A count given with --release-units is kept. " \
                 "Default: the CPUs this process may use (CRYSTAL_WORKERS when set)"

  # The help of `--release-units` (see `Compiler#release_units`).
  RELEASE_UNITS_HELP = "Build an optimized single-module program as NUM parts in parallel " \
                       "(release partitions, or object files with --no-release-partitions). " \
                       "Default: 8, or 16 with 16 or more fast cores, cores to spare and a thread limit of at least 16. " \
                       "The program depends on the count: a published build gives it (the Makefile gives 8)"

  # Runs the command line in *options*.
  #
  # *codegen_worker_executable* is the compiler executable to start as
  # object-file workers (see `Compiler#codegen_worker_executable`). Only the
  # compiler's own main program passes it: a program that embeds the command
  # is not a compiler executable and compiles objects in-process.
  # Zeroes dead stack slots below `Command.run` before entering `#run` so
  # uninitialized slots in `#run`'s large dispatch frame do not trap stale
  # startup addresses that can later alias a Boehm GC heap chunk.
  @[NoInline]
  private def self.scrub_command_stack(depth : Int32 = 4) : Nil
    {% unless flag?(:gc_none) || flag?(:wasm32) %}
      buffer = uninitialized StaticArray(UInt64, 256)
      ptr = buffer.to_unsafe.as(Void*)
      Intrinsics.memset(ptr, 0_u8, sizeof(typeof(buffer)), true)
      scrub_command_stack(depth - 1) if depth > 1
      LibGC.is_heap_ptr(ptr)
    {% end %}
  end

  def self.run(options = ARGV, *, codegen_worker_executable : String? = nil)
    GCTuning.configure_from_env
    # Takes the build server handoff out of the environment before anything
    # starts another process.
    InferReuse.handoff
    command = new(options, codegen_worker_executable)
    scrub_command_stack
    command.run
  end

  private getter options
  @compiler : Compiler?
  @memory_budget : MemoryBudget?
  @prebuilt_cache : String?
  @prebuilt_cache_sha256 : String?
  @export_prebuilt_cache : String?

  def initialize(@options : Array(String), @codegen_worker_executable : String? = nil)
    @original_options = @options.dup
    @color = Colorize.default_enabled?(STDOUT, STDERR)
    @error_trace = false
    @progress_tracker = ProgressTracker.new
    @object_stage_handoff = true
  end

  def run
    command = options.first?
    case
    when !command
      puts USAGE
      exit
    when command == "init"
      options.shift
      init
    when "build".starts_with?(command)
      if InferReuse.client?(options[1..])
        InferReuse::Client.run(options.dup)
      end
      options.shift
      build(ENV)
      report_warnings
      exit 1 if warnings_fail_on_exit?
    when "play".starts_with?(command)
      options.shift
      {% if flag?(:without_playground) %}
        puts "Crystal was compiled without playground support"
        puts "Try the online code evaluation and sharing tool at https://play.crystal-lang.org"
        exit 1
      {% else %}
        playground
      {% end %}
    when "deps".starts_with?(command)
      STDERR.puts "Please use 'shards': 'crystal deps' has been removed"
      exit 1
    when "docs".starts_with?(command)
      options.shift
      docs
    when command == "env"
      options.shift
      env
    when command == "eval"
      options.shift
      eval
    when command.in?("i", "interactive", "interpret")
      STDERR.puts "'crystal #{command}' has been removed: crystal-alpha has no interpreter; use 'crystal run FILE' to build and run a program"
      exit 1
    when command == "run"
      options.shift
      run_command(single_file: false)
    when "spec/".starts_with?(command)
      options.shift
      spec
    when "tool".starts_with?(command)
      options.shift
      tool
    when command == "clear_cache"
      options.shift
      clear_cache
    when command == InferReuse::Server::COMMAND
      # Internal: started by `crystal build` to keep typed programs (see
      # `InferReuse`).
      InferReuse::Server.main(options[1]? || abort!("missing the build server socket", :USAGE_ERROR))
    when command == CodegenWorker::COMMAND
      # Internal: started by the compiler itself to build object files.
      CodegenWorker.new.perform
    when command == Compiler::ObjectStage::COMMAND
      # Internal: the compiler replaced itself with this to end a build.
      options.shift
      object_stage
      report_warnings
      exit 1 if warnings_fail_on_exit?
    when command == "watch"
      options.shift
      watch
    when "help".starts_with?(command), "--help" == command, "-h" == command
      puts USAGE
      exit
    when "version".starts_with?(command), "--version" == command, "-v" == command
      puts Crystal::Config.description
      exit
    when File.file?(command)
      run_command(single_file: true)
    else
      if command.ends_with?(".cr")
        abort! "file '#{command}' does not exist", :USAGE_ERROR
      elsif external_command = Process.find_executable("crystal-#{command}")
        options.shift

        crystal_exec_path = Crystal::Config.exec_path
        path = [crystal_exec_path, ENV["PATH"]?].compact!.join(Process::PATH_DELIMITER)

        {% if flag?(:win32) %}
          # FIXME: `Process.exec` doesn't work as expected on Windows, see https://github.com/crystal-lang/crystal/issues/14422
          options.unshift external_command
          exit_status, _ = Process.run(options, env: {
            "PATH"              => path,
            "CRYSTAL_EXEC_PATH" => crystal_exec_path,
          }, input: :inherit, output: :inherit, error: :inherit) do |process|
            # FIXME: There's a race condition between creating the sub-process and
            # registering the `on_terminate` callback.
            # Should be fixed with https://github.com/crystal-lang/crystal/issues/14422

            Process.on_terminate do
              process.terminate
            end
          end
          ::exit exit_status
        {% else %}
          Process.exec(external_command, options, env: {
            "PATH"              => path,
            "CRYSTAL_EXEC_PATH" => crystal_exec_path,
          })
        {% end %}
      else
        abort! "unknown command: #{command}", :USAGE_ERROR
      end
    end
  rescue ex : Crystal::CodeError
    report_warnings

    ex.color = @color
    ex.error_trace = @error_trace
    if @config.try(&.output_format) == "json"
      STDERR.puts ex.to_json
    else
      STDERR.puts ex
    end
    exit 1
  rescue ex : Crystal::Error
    report_warnings

    # This unwraps nested errors which could be caused by `require` which wraps
    # errors in order to trace the require path. The causes are listed similarly
    # to `#inspect_with_backtrace` but without the backtrace.
    while cause = ex.cause
      print_error ex.message
      ex = cause
    end

    abort! ex.message, :CODE_ERROR
  rescue ex : OptionParser::Exception
    abort! ex.message, :USAGE_ERROR
  rescue ex : CompilerError
    print_error ex.message
    ::exit ex.status
  rescue ex
    report_warnings

    ex.inspect_with_backtrace STDERR
    abort! "you've found a bug in the Crystal compiler. Please open an issue, including source code that will allow us to reproduce the bug: https://github.com/crystal-lang/crystal/issues", :SOFTWARE_ERROR
  end

  private def tool
    tool = options.first?
    case
    when !tool
      puts COMMANDS_USAGE
      exit
    when "context".starts_with?(tool)
      options.shift
      context
    when "format".starts_with?(tool)
      options.shift
      format
    when "flags" == tool
      options.shift
      flags
    when "expand".starts_with?(tool)
      options.shift
      expand
    when "hierarchy".starts_with?(tool)
      options.shift
      hierarchy
    when "dependencies".starts_with?(tool)
      options.shift
      dependencies
    when "implementations".starts_with?(tool)
      options.shift
      implementations
    when "types".starts_with?(tool)
      options.shift
      types
    when "unreachable".starts_with?(tool)
      options.shift
      unreachable
    when "macro_code_coverage".starts_with?(tool)
      options.shift
      macro_code_coverage
    when "strict" == tool
      options.shift
      strict
    when "--help" == tool, "-h" == tool
      puts COMMANDS_USAGE
      exit
    else
      abort! "unknown tool: #{tool}", :USAGE_ERROR
    end
  end

  private def init
    Init.run(options)
  end

  private def build(environment)
    config = create_compiler "build"
    export_directory = @export_prebuilt_cache
    seed_directory = @prebuilt_cache || environment["CRYSTAL_PREBUILT_CACHE"]?.presence
    if seed_directory || export_directory
      # A normal fallback would allocate the same impossible roster.
      compiler = config.compiler
      if compiler.single_module? && compiler.release_partitions? && compiler.optimization_mode.o3? &&
         compiler.release_units > PrebuiltCache::MAX_PARTITION_COUNT
        raise CompilerError.new("can't prepare prebuilt cache: oversized manifest")
      end
    end
    if export_directory
      begin
        PrebuiltCache.check_export_destination(export_directory, config.output_filename)
      rescue error : PrebuiltCache::Refusal | IO::Error
        raise CompilerError.new("can't export prebuilt cache: #{error.message}")
      end
    end
    config.compiler.object_stage_handoff = @object_stage_handoff && export_directory.nil?
    config.compiler.prebuilt_export_directory = export_directory
    if handoff = InferReuse.handoff
      config.compiler.infer_reuse_handoff = handoff
      config.compiler.infer_reuse_argv = @original_options
    end
    config.compiler.infer_persist_argv = @original_options
    config.compiler.infer_reuse_digest_filename = ENV.delete(InferReuse::DIGEST_VARIABLE)
    if seed_directory || export_directory
      begin
        CacheDir.instance.dir(config.sources.first.filename) do |candidate|
          PrebuiltCache.check_read_only_root(seed_directory, candidate, config.output_filename, export_directory) if seed_directory
          PrebuiltCache.check_export_root(export_directory, candidate) if export_directory
        end
      rescue error : PrebuiltCache::Refusal | IO::Error
        raise CompilerError.new("unsafe prebuilt cache: #{error.message}")
      end
    end
    if seed_directory
      pin = @prebuilt_cache_sha256 || environment["CRYSTAL_PREBUILT_CACHE_SHA256"]?
      config.compiler.seed_prebuilt_cache(seed_directory, config.sources, pin)
    end
    config.build
  end

  # Ends the build another compiler process handed over (see
  # `Compiler::ObjectStage`): object files, link, reports.
  private def object_stage
    handoff_filename = options.first? || abort!("missing the object stage handoff file", :USAGE_ERROR)
    handoff = Compiler::ObjectStage.read_handoff(handoff_filename)
    @color = handoff.color?
    compiler = handoff.to_compiler
    @compiler = compiler
    Compiler::ObjectStage.new(handoff, compiler, @progress_tracker).perform
  end

  private def hierarchy
    config, result = compile_no_codegen "tool hierarchy", hierarchy: true, top_level: true
    @progress_tracker.stage("Tool (hierarchy)") do
      Crystal.print_hierarchy result.program, STDOUT, config.hierarchy_exp, config.output_format
    end
  end

  private def run_command(single_file = false)
    config = create_compiler "run", run: true, single_file: single_file
    config.compiler.dsymutil = true if config.compiler.dsymutil.nil?
    if config.specified_output
      config.compiler.object_stage_handoff = @object_stage_handoff
      config.build
      report_warnings
      exit 1 if warnings_fail_on_exit?
      return
    end

    reservation = reserve_temp_executable(config.output_filename)
    config.compiler.emit_base_filename = config.emit_base_filename
    config.compiler.build config.sources, reservation

    unless config.compiler.no_codegen?
      report_warnings
      exit 1 if warnings_fail_on_exit?

      execute reservation.path, config.arguments
    end
  end

  private def types
    _, result = compile_no_codegen "tool types"
    @progress_tracker.stage("Tool (types)") do
      Crystal.print_types result.node
    end
  end

  private def compile_no_codegen(command, wants_doc = false, hierarchy = false, no_cleanup = false, cursor_command = false, top_level = false, path_filter = false, unreachable_command = false, allowed_formats = ["text", "json"])
    config = create_compiler command, no_codegen: true, hierarchy: hierarchy, cursor_command: cursor_command, path_filter: path_filter, unreachable_command: unreachable_command, allowed_formats: allowed_formats
    config.compiler.no_codegen = true
    config.compiler.no_cleanup = no_cleanup
    config.compiler.wants_doc = wants_doc
    result = top_level ? config.top_level_semantic : config.compile
    {config, result}
  end

  # Reserves the path of the executable that `run`, `spec` and `eval` link
  # and run (see `TempExecutable`), after deleting the ones stopped
  # compilers left behind. The executable and its debug files are deleted
  # when the compiler exits, also when it exits early with an error or a
  # signal stops it while it compiles, links or runs `dsymutil` (see
  # `SignalCleanup`); `#execute` deletes them as soon as the program ends.
  private def reserve_temp_executable(basename : String) : TempExecutable::Reservation
    cache_directory = CacheDir.instance.dir
    TempExecutable.delete_stale(cache_directory)
    reservation = TempExecutable::Reservation.new(basename, cache_directory)
    at_exit { reservation.cleanup }
    SignalCleanup.register { reservation.cleanup }
    reservation
  end

  private def execute(output_filename, run_args, *, error_on_exit = false)
    time = @time && !@progress_tracker.stats?
    status, elapsed_time = @progress_tracker.stage("Execute") do
      elapsed = Time.measure do
        Process.run(output_filename, args: run_args, input: Process::Redirect::Inherit, output: Process::Redirect::Inherit, error: Process::Redirect::Inherit) do |process|
          {% unless flag?(:wasm32) %}
            # Ignore the signal so we don't exit the running process
            # (the running process can still handle this signal)
            Process.ignore_interrupts!
          {% end %}
          {% unless flag?(:win32) || flag?(:wasm32) %}
            # SIGTERM and SIGHUP go on to the program; the executable and
            # its debug files are deleted once it has ended, so a program
            # that survives the signal keeps them. A signal the compiler
            # was started with ignored stays ignored.
            {Signal::TERM, Signal::HUP}.each do |signal|
              next if SignalCleanup.ignored?(signal)

              signal.trap do |received|
                process.signal(received)
              rescue RuntimeError
                # The program has already ended.
              end
            end
          {% end %}
        end
      end
      {$?, elapsed}
    ensure
      TempExecutable.delete(output_filename)
    end

    if time
      puts "Execute: #{elapsed_time}"
    end

    if (exit_code = status.exit_code?) && !error_on_exit
      exit exit_code
    end

    unless status.exit_reason.normal?
      STDERR.puts status.description
      STDERR.flush
    end

    exit 1
  end

  record CompilerConfig,
    compiler : Compiler,
    sources : Array(Compiler::Source),
    output_filename : String,
    emit_base_filename : String?,
    arguments : Array(String),
    specified_output : Bool,
    hierarchy_exp : String?,
    cursor_location : String?,
    output_format : String,
    includes : Array(String),
    excludes : Array(String),
    verbose : Bool,
    check : Bool,
    tallies : Bool do
    def compile(output_filename = self.output_filename)
      compiler.emit_base_filename = emit_base_filename || output_filename.rchop(File.extname(output_filename))
      compiler.compile sources, output_filename
    end

    def build(output_filename = self.output_filename) : Nil
      compiler.emit_base_filename = emit_base_filename || output_filename.rchop(File.extname(output_filename))
      compiler.build sources, output_filename
    end

    def compile_configure_program(output_filename = self.output_filename, &)
      compiler.emit_base_filename = emit_base_filename || output_filename.rchop(File.extname(output_filename))
      compiler.compile_configure_program sources, output_filename do |program|
        yield program
      end
    end

    def top_level_semantic
      compiler.top_level_semantic sources
    end
  end

  private def create_compiler(command, no_codegen = false, run = false,
                              hierarchy = false, cursor_command = false,
                              single_file = false, dependencies = false,
                              path_filter = false, unreachable_command = false,
                              allowed_formats = ["text", "json"])
    compiler = new_compiler
    compiler.progress_tracker = @progress_tracker
    compiler.no_codegen = no_codegen
    link_flags = [] of String
    filenames = [] of String
    has_stdin_filename = false
    opt_filenames = nil
    opt_arguments = nil
    opt_output_filename = nil
    specified_output = false
    hierarchy_exp = nil
    cursor_location = nil
    output_format = nil
    excludes = [] of String
    includes = [] of String
    verbose = false
    check = false
    tallies = false

    option_parser = parse_with_crystal_opts do |opts|
      opts.banner = "Usage: crystal #{command} [options] [programfile] [--] [arguments]\n\nOptions:"

      unless no_codegen
        unless run
          opts.on("--cross-compile", "cross-compile") do |cross_compile|
            compiler.cross_compile = true
          end
          opts.on("--shared", "Generate a shared library (.so/.dylib)") do
            compiler.shared = true
          end
        end
        opts.on("-d", "--debug", "Add full symbolic debug info") do
          compiler.debug = Crystal::Debug::All
        end
        opts.on("--no-debug", "Skip any symbolic debug info") do
          compiler.debug = Crystal::Debug::None
        end
        opts.on("--dsymutil", "Run dsymutil after linking on macOS, so backtraces show file and line numbers") do
          compiler.dsymutil = true
        end
        opts.on("--no-dsymutil", "Skip dsymutil after linking on macOS") do
          compiler.dsymutil = false
        end
        opts.on("--wasm-names", "Keep function names in a wasm32 module, for profiling") do
          compiler.wasm_names = true
        end

        opts.on("--frame-pointers auto|always|non-leaf", "Control the preservation of frame pointers") do |value|
          if frame_pointers = FramePointers.parse?(value)
            compiler.frame_pointers = frame_pointers
          else
            abort! "Invalid value `#{value}` for frame-pointers", :USAGE_ERROR
          end
        end
      end

      opts.on("-D FLAG", "--define FLAG", "Define a compile-time flag") do |flag|
        compiler.flags << flag
      end

      unless no_codegen
        valid_emit_values = Compiler::EmitTarget.names
        valid_emit_values.map!(&.gsub('_', '-').downcase)

        opts.on("--emit [#{valid_emit_values.join('|')}]", "Comma separated list of types of output for the compiler to emit") do |emit_values|
          compiler.emit_targets |= validate_emit_values(emit_values.split(',').map(&.strip))
        end

        opts.on("--x86-asm-syntax att|intel", "X86 dialect for --emit=asm: AT&T (default), Intel") do |value|
          case value = LLVM::InlineAsmDialect.parse?(value)
          in Nil
            abort! "Invalid value `#{value}` for x86-asm-syntax", :USAGE_ERROR
          in .att?
            # Do nothing
          in .intel?
            LLVM.parse_command_line_options({"", "-x86-asm-syntax=intel"})
          end
        end
      end

      if hierarchy
        opts.on("-e NAME", "Filter types by NAME regex") do |exp|
          hierarchy_exp = exp
        end
      end

      if cursor_command
        opts.on("-c LOC", "--cursor LOC", "Cursor location with LOC as path/to/file.cr:line:column") do |cursor|
          cursor_location = cursor
        end
      end

      if dependencies
        opts.on("-i <path>", "--include <path>", "Include path") do |f|
          includes << f
        end

        opts.on("-e <path>", "--exclude <path>", "Exclude path (default: lib)") do |f|
          excludes << f
        end

        opts.on("--verbose", "Show skipped and filtered paths") do
          verbose = true
        end
      end

      opts.on("-f #{allowed_formats.join("|")}", "--format #{allowed_formats.join("|")}", "Output format: #{allowed_formats[0]} (default), #{allowed_formats[1..].join(", ")}") do |f|
        output_format = f
      end

      if unreachable_command
        opts.on("--tallies", "Print reachable methods and their call counts as well") do
          tallies = true
        end

        opts.on("--check", "Exits with error if there is any unreachable code") do |f|
          check = true
        end
      end

      opts.on("--error-trace", "Show full error trace") do
        compiler.show_error_trace = true
        @error_trace = true
      end

      opts.on("-h", "--help", "Show this message") do
        puts opts
        exit
      end

      if path_filter
        opts.on("-i <path>", "--include <path>", "Include path") do |f|
          includes << f
        end

        opts.on("-e <path>", "--exclude <path>", "Exclude path (default: lib)") do |f|
          excludes << f
        end
      end

      unless no_codegen
        opts.on("--ll", "Dump ll to Crystal's cache directory") do
          compiler.dump_ll = true
        end
        opts.on("--link-flags FLAGS", "Additional flags to pass to the linker") do |some_link_flags|
          link_flags << some_link_flags
        end
        target_specific_opts(opts, compiler)
        setup_compiler_warning_options(opts, compiler)
      end

      opts.on("--no-color", "Disable colored output") do
        @color = false
        compiler.color = false
      end

      unless no_codegen
        opts.on("--no-codegen", "Don't do code generation") do
          compiler.no_codegen = true
        end
        opts.on("-o FILE", "--output FILE", "Output path. If a directory, the filename is derived from the first source file (default: ./)") do |an_output_filename|
          opt_output_filename = an_output_filename
          specified_output = true
        end
      end

      opts.on("--prelude ", "Use given file as prelude") do |prelude|
        compiler.prelude = prelude
      end

      unless no_codegen
        opts.on("--release", "Compile in release mode (-O3 --single-module)") do
          compiler.release!
        end
        opts.on("-O LEVEL", "Optimization mode: 0 (default), 1, 2, 3, s, z") do |level|
          if mode = Compiler::OptimizationMode.from_level?(level)
            compiler.optimization_mode = mode
          else
            raise Error.new("Invalid optimization mode: O#{level}")
          end
        end
      end

      opts.on("-s", "--stats", "Enable statistics output") do
        @progress_tracker.stats = true
      end

      opts.on("-p", "--progress", "Enable progress output") do
        @progress_tracker.progress = true
      end

      opts.on("-t", "--time", "Enable execution time output") do
        @time = true
      end

      unless no_codegen
        opts.on("--single-module", "Generate a single LLVM module") do
          compiler.single_module = true
        end
        opts.on("--threads NUM", THREADS_HELP) do |thread_limit_text|
          compiler.n_threads = thread_limit_from!(thread_limit_text, "--threads")
        end
        opts.on("--release-units NUM", RELEASE_UNITS_HELP) do |release_units|
          compiler.release_units = release_units.to_i? || raise Error.new("Invalid release unit count: #{release_units}")
        end
        opts.on("--no-release-islands", "With --no-release-partitions, optimize a release build emitted in parts as one whole module (by default the self-contained Mica and BigNum engines are optimized on a thread of their own)") do
          compiler.release_islands = false
        end
        opts.on("--release-partitions", "Split a release build into --release-units partitions before optimizing, and optimize them in parallel (the default)") do
          compiler.release_partitions = true
        end
        opts.on("--no-release-partitions", "Optimize a release build as one module, then split it for emission (slower to build)") do
          compiler.release_partitions = false
        end
        opts.on("--release-partition-workers NUM", "Optimize at most NUM release partitions at the same time (by default as many as fit in the memory budget or the machine's memory)") do |worker_count|
          compiler.release_partition_workers = parse_release_partition_workers(worker_count)
        end
        opts.on("--object-memory-budget MEGABYTES", "Memory the object file workers may use together (default 512 per thread, at most a fifth of this machine's memory)") do |megabytes|
          megabyte_count = megabytes.to_i64? || raise Error.new("Invalid object memory budget: #{megabytes}")
          raise Error.new("Invalid object memory budget: #{megabytes}") if megabyte_count < 1
          compiler.codegen_worker_memory_budget_bytes = megabyte_count * 1024 * 1024
        end
        opts.on("--memory-budget SIZE", "Fit the compilation in about SIZE of memory, for example 4G or 4096M (also CRYSTAL_MEMORY_BUDGET): collect garbage more often near the budget, keep less LLVM IR in memory, share the budget among the object file workers, optimize fewer release partitions at a time; without it a container's memory limit is the budget") do |size|
          @memory_budget = MemoryBudget.parse(size)
        end
        opts.on("--no-object-stage-handoff", "Build object files and link from the compiler process that generated the code") do
          @object_stage_handoff = false
        end
        opts.on("--resident-ir-mb NUM", "Keep at most about NUM megabytes of LLVM IR in memory during IR generation, spilling idle modules to the cache directory (default #{Crystal::Compiler::DEFAULT_RESIDENT_IR_MEGABYTES}, 0 is no limit)") do |resident_ir_megabytes|
          compiler.resident_ir_megabytes = resident_ir_megabytes.to_i? || raise Error.new("Invalid amount of resident IR: #{resident_ir_megabytes}")
        end
        opts.on("--resident-modules NUM", "Keep at most NUM idle LLVM modules in memory during IR generation, spilling the others to the cache directory (default #{Crystal::Compiler::DEFAULT_RESIDENT_MODULES}, 0 is no limit)") do |resident_modules|
          compiler.resident_modules = resident_modules.to_i? || raise Error.new("Invalid resident module count: #{resident_modules}")
        end
        opts.on("--module-segment-instructions NUM", "Compile a type whose functions hold more than NUM LLVM instructions as several object files (default #{Crystal::Compiler::DEFAULT_MODULE_SEGMENT_INSTRUCTIONS}, 0 is one object file per type)") do |module_segment_instructions|
          compiler.module_segment_instructions = module_segment_instructions.to_i? || raise Error.new("Invalid number of instructions per module segment: #{module_segment_instructions}")
        end
        unless run
          opts.on("--target TRIPLE", "Target triple") do |triple|
            compiler.codegen_target = Codegen::Target.new(triple)
          end
        end
        opts.on("--verbose", "Display executed commands") do
          compiler.verbose = true
        end
        opts.on("--static", "Link statically") do
          compiler.static = true
        end
        opts.on("--incremental", "Enable incremental compilation (file fingerprinting and parse cache)") do
          compiler.incremental = true
        end
        if command == "build"
          opts.on("--prebuilt-cache DIR", "Seed an empty cache from a verified prebuilt cache bundle (also CRYSTAL_PREBUILT_CACHE)") do |directory|
            @prebuilt_cache = directory
          end
          opts.on("--prebuilt-cache-sha256 HEX", "Trusted manifest SHA256 (also CRYSTAL_PREBUILT_CACHE_SHA256)") do |pin|
            @prebuilt_cache_sha256 = pin
          end
          opts.on("--export-prebuilt-cache DIR", "Export verified prebuilt cache objects and manifest to a new directory") do |directory|
            @export_prebuilt_cache = directory
          end
        end
        opts.on("--no-cache", "Disable all compilation caching (force full rebuild)") do
          compiler.no_cache = true
        end
        opts.on("--straight-through", "Build once for CI: read and write no cache file and skip the work that serves only a later build (also CRYSTAL_STRAIGHT_THROUGH=1)") do
          compiler.straight_through = true
        end
      end

      opts.on("--stdin-filename ", "Source file name to be read from STDIN") do |stdin_filename|
        has_stdin_filename = true
        filenames << stdin_filename
      end

      if single_file
        opts.before_each do |arg|
          opts.stop if !arg.starts_with?('-') && arg.ends_with?(".cr")
          opts.stop if File.file?(arg)
        end
      end

      opts.unknown_args do |before, after|
        opt_filenames = before
        opt_arguments = after
      end
    end

    compiler.link_flags = link_flags.join(' ') unless link_flags.empty?

    filenames += opt_filenames.not_nil!
    arguments = opt_arguments.not_nil!

    if single_file && (files = filenames[1..-1]?)
      arguments = files + arguments
      filenames = [filenames[0]]
    end

    if filenames.size == 0 || (cursor_command && cursor_location.nil?)
      STDERR.puts option_parser
      exit 1
    end

    sources = [] of Compiler::Source
    if has_stdin_filename
      sources << Compiler::Source.new(filenames.shift, STDIN.gets_to_end)
    end
    sources.concat gather_sources(filenames)

    output_extension = compiler.cross_compile? ? compiler.codegen_target.object_extension : compiler.codegen_target.executable_extension

    # FIXME: The explicit cast should not be necessary (#15472)
    output_path = ::Path[opt_output_filename.as?(String) || "./"]

    if output_path.ends_with_separator? || File.directory?(output_path)
      first_filename = sources.first.filename
      output_filename = (output_path / "#{::Path[first_filename].stem}#{output_extension}").normalize.to_s

      # Check if we'll overwrite the main source file
      if !compiler.no_codegen? && !run && first_filename == File.expand_path(output_filename)
        abort! "compilation will overwrite source file '#{Crystal.relative_filename(first_filename)}', either change its extension to '.cr' or specify an output file with '-o'", :USAGE_ERROR
      end
    else
      output_filename = output_path.to_s
      if output_path.extension.empty?
        output_filename += output_extension
      end
    end

    # The memory budget: --memory-budget, or else CRYSTAL_MEMORY_BUDGET, or
    # else the memory limit of the container or process, where one is set.
    if memory_budget = @memory_budget || ENV["CRYSTAL_MEMORY_BUDGET"]?.presence.try { |size| MemoryBudget.parse(size) } || MemoryBudget.from_system_limit
      memory_budget.apply(compiler)
    end

    apply_straight_through_setting(compiler, codegen: !no_codegen)

    # CRYSTAL_NO_CACHE env var (command-line flags take precedence)
    if !compiler.incremental? && !compiler.no_cache?
      if ENV["CRYSTAL_NO_CACHE"]? == "1"
        compiler.no_cache = true
      end
    end

    output_format ||= allowed_formats[0]
    unless output_format.in?(allowed_formats)
      abort! "You have input an invalid format: #{output_format}. Supported formats: #{allowed_formats.join(", ")}", :USAGE_ERROR
    end

    abort! "maximum number of threads cannot be lower than 1", :USAGE_ERROR if compiler.n_threads < 1
    abort! "number of release units cannot be lower than 1", :USAGE_ERROR if compiler.release_units < 1
    abort! "number of resident modules cannot be lower than 0", :USAGE_ERROR if compiler.resident_modules < 0
    abort! "megabytes of resident IR cannot be lower than 0", :USAGE_ERROR if compiler.resident_ir_megabytes < 0
    abort! "instructions per module segment cannot be lower than 0", :USAGE_ERROR if compiler.module_segment_instructions < 0

    if compiler.no_cache? && compiler.incremental?
      raise CompilerError.new("--no-cache and --incremental are mutually exclusive", :USAGE_ERROR)
    end

    if !compiler.no_codegen? && !run && Dir.exists?(output_filename)
      abort! "can't use `#{output_filename}` as output filename because it's a directory", :USAGE_ERROR
    end

    if run
      emit_base_filename = ::Path[sources.first.filename].stem
    end

    @config = CompilerConfig.new compiler, sources, output_filename, emit_base_filename,
      arguments, specified_output, hierarchy_exp, cursor_location, output_format.not_nil!,
      includes, excludes, verbose, check, tallies
  end

  private def gather_sources(filenames)
    filenames.map do |filename|
      filename = File.expand_path(filename)
      Compiler::Source.new(filename, File.read(filename))
    end
  rescue exc : IO::Error
    abort! exc, :CODE_ERROR
  end

  # Reads `CRYSTAL_STRAIGHT_THROUGH`: `1` asks for `--straight-through`; unset,
  # empty or `0` leaves the build as the command line has it; anything else is
  # refused. A straight-through build and an incremental build are refused
  # together, from the option or from the variable. *codegen* is false for a
  # command that generates no code, where the variable is only checked.
  private def apply_straight_through_setting(compiler : Compiler, *, codegen : Bool = true) : Nil
    case value = ENV["CRYSTAL_STRAIGHT_THROUGH"]?
    when nil, "", "0"
      # Off, unless the command line asks for it.
    when "1"
      if codegen
        if compiler.incremental?
          raise CompilerError.new("CRYSTAL_STRAIGHT_THROUGH=1 and --incremental are mutually exclusive", :USAGE_ERROR)
        end
        compiler.straight_through = true
      end
    else
      raise CompilerError.new("CRYSTAL_STRAIGHT_THROUGH must be 1, 0 or empty, got #{value.inspect}", :USAGE_ERROR)
    end

    if compiler.straight_through? && compiler.incremental?
      raise CompilerError.new("--straight-through and --incremental are mutually exclusive", :USAGE_ERROR)
    end
    if compiler.straight_through? && compiler.emit_targets.llvm_bc?
      raise CompilerError.new("--emit llvm-bc and --straight-through are mutually exclusive: the bitcode is copied from the cache, which a straight-through build does not write", :USAGE_ERROR)
    end
  end

  private def setup_simple_compiler_options(compiler, opts)
    opts.on("--straight-through", "Build once for CI: read and write no cache file and skip the work that serves only a later build (also CRYSTAL_STRAIGHT_THROUGH=1)") do
      compiler.straight_through = true
    end
    opts.on("-d", "--debug", "Add full symbolic debug info") do
      compiler.debug = Crystal::Debug::All
    end
    opts.on("--no-debug", "Skip any symbolic debug info") do
      compiler.debug = Crystal::Debug::None
    end
    opts.on("--dsymutil", "Run dsymutil after linking on macOS, so backtraces show file and line numbers") do
      compiler.dsymutil = true
    end
    opts.on("--no-dsymutil", "Skip dsymutil after linking on macOS") do
      compiler.dsymutil = false
    end
    opts.on("-D FLAG", "--define FLAG", "Define a compile-time flag") do |flag|
      compiler.flags << flag
    end
    opts.on("--error-trace", "Show full error trace") do
      @error_trace = true
      compiler.show_error_trace = true
    end
    opts.on("--release", "Compile in release mode (-O3 --single-module)") do
      compiler.release!
    end
    opts.on("-O LEVEL", "Optimization mode: 0 (default), 1, 2, 3, s, z") do |level|
      if mode = Compiler::OptimizationMode.from_level?(level)
        compiler.optimization_mode = mode
      else
        raise Error.new("Invalid optimization mode: O#{level}")
      end
    end
    opts.on("--single-module", "Generate a single LLVM module") do
      compiler.single_module = true
    end
    opts.on("--threads NUM", THREADS_HELP) do |thread_limit_text|
      compiler.n_threads = thread_limit_from!(thread_limit_text, "--threads")
    end
    opts.on("--release-units NUM", RELEASE_UNITS_HELP) do |release_units|
      compiler.release_units = release_units.to_i? || raise Error.new("Invalid release unit count: #{release_units}")
    end
    opts.on("--no-release-islands", "With --no-release-partitions, optimize a release build emitted in parts as one whole module (by default the self-contained Mica and BigNum engines are optimized on a thread of their own)") do
      compiler.release_islands = false
    end
    opts.on("--release-partitions", "Split a release build into --release-units partitions before optimizing, and optimize them in parallel (the default)") do
      compiler.release_partitions = true
    end
    opts.on("--no-release-partitions", "Optimize a release build as one module, then split it for emission (slower to build)") do
      compiler.release_partitions = false
    end
    opts.on("--release-partition-workers NUM", "Optimize at most NUM release partitions at the same time (by default as many as fit in the memory budget or the machine's memory)") do |worker_count|
      compiler.release_partition_workers = parse_release_partition_workers(worker_count)
    end
    opts.on("--resident-ir-mb NUM", "Keep at most about NUM megabytes of LLVM IR in memory during IR generation, spilling idle modules to the cache directory (default #{Crystal::Compiler::DEFAULT_RESIDENT_IR_MEGABYTES}, 0 is no limit)") do |resident_ir_megabytes|
      compiler.resident_ir_megabytes = resident_ir_megabytes.to_i? || raise Error.new("Invalid amount of resident IR: #{resident_ir_megabytes}")
    end
    opts.on("--resident-modules NUM", "Keep at most NUM idle LLVM modules in memory during IR generation, spilling the others to the cache directory (default #{Crystal::Compiler::DEFAULT_RESIDENT_MODULES}, 0 is no limit)") do |resident_modules|
      compiler.resident_modules = resident_modules.to_i? || raise Error.new("Invalid resident module count: #{resident_modules}")
    end
    opts.on("--module-segment-instructions NUM", "Compile a type whose functions hold more than NUM LLVM instructions as several object files (default #{Crystal::Compiler::DEFAULT_MODULE_SEGMENT_INSTRUCTIONS}, 0 is one object file per type)") do |module_segment_instructions|
      compiler.module_segment_instructions = module_segment_instructions.to_i? || raise Error.new("Invalid number of instructions per module segment: #{module_segment_instructions}")
    end
    opts.on("-s", "--stats", "Enable statistics output") do
      compiler.progress_tracker.stats = true
    end
    opts.on("-p", "--progress", "Enable progress output") do
      compiler.progress_tracker.progress = true
    end
    opts.on("-t", "--time", "Enable execution time output") do
      @time = true
    end
    opts.on("-h", "--help", "Show this message") do
      puts opts
      exit
    end
    opts.on("--no-color", "Disable colored output") do
      @color = false
      compiler.color = false
    end
    opts.on("--incremental", "Enable incremental compilation (file fingerprinting and parse cache)") do
      compiler.incremental = true
    end
    opts.on("--no-cache", "Disable all compilation caching (force full rebuild)") do
      compiler.no_cache = true
    end
    target_specific_opts(opts, compiler)
    setup_compiler_warning_options(opts, compiler)
    opts.invalid_option { }
  end

  # The count of `--release-partition-workers`: a positive number.
  private def parse_release_partition_workers(text : String) : Int32
    worker_count = text.to_i?
    raise Error.new("Invalid release partition worker count: #{text}") unless worker_count && worker_count > 0

    worker_count
  end

  private def target_specific_opts(opts, compiler)
    opts.on("--mcpu CPU", "Target CPU: a portable baseline when omitted, 'native' for this machine, 'help' to list") do |cpu|
      if cpu == "native"
        compiler.target_this_machine
      else
        compiler.mcpu = cpu
        if cpu == "help"
          # LLVM will display a help message the moment the target machine is
          # created, but "help" is not a valid CPU name, so exit immediately
          compiler.create_target_machine
          exit
        end
      end
    end
    opts.on("--mattr FEATURES", "Target specific features, added to those of the CPU") do |features|
      compiler.mattr = Codegen::Target.join_features(compiler.mattr || "", features)
    end
    opts.on("--mcmodel MODEL", "Target specific code model") do |mcmodel|
      compiler.mcmodel = case mcmodel
                         when "default" then LLVM::CodeModel::Default
                         when "tiny"    then LLVM::CodeModel::Tiny
                         when "small"   then LLVM::CodeModel::Small
                         when "kernel"  then LLVM::CodeModel::Kernel
                         when "medium"  then LLVM::CodeModel::Medium
                         when "large"   then LLVM::CodeModel::Large
                         else
                           abort! "--mcmodel should be one of: default, kernel, tiny, small, medium, large", :USAGE_ERROR
                         end
    end
  end

  private def setup_compiler_warning_options(opts, compiler)
    opts.on("--warnings all|none", "Which warnings to detect. (default: all)") do |w|
      compiler.warnings.level = case w
                                when "all"
                                  Crystal::WarningLevel::All
                                when "none"
                                  Crystal::WarningLevel::None
                                else
                                  abort! "--warnings should be all, or none", :USAGE_ERROR
                                end
    end
    opts.on("--error-on-warnings", "Treat warnings as errors.") do |w|
      compiler.warnings.error_on_warnings = true
    end
    opts.on("--exclude-warnings <path>", "Exclude warnings from path (default: lib)") do |f|
      compiler.warnings.exclude_lib_path = false
      compiler.warnings.exclude_path(f)
    end

    compiler.warnings.exclude_lib_path = true
  end

  private def validate_emit_values(values)
    emit_targets = Compiler::EmitTarget::None
    values.each do |value|
      if target = Compiler::EmitTarget.parse?(value.gsub('-', '_'))
        emit_targets |= target
      else
        abort! "invalid emit value '#{value}'", :USAGE_ERROR
      end
    end
    emit_targets
  end

  private def abort!(msg, exit : Command::Exit)
    print_error(msg)
    exit exit.to_i
  end

  private def print_error(msg)
    # This is for the case where the main command is wrong
    @color = false if ARGV.includes?("--no-color") || !Colorize.default_enabled?(STDOUT, STDERR)
    Crystal.print_error(msg, @color)
  end

  private def self.crystal_opts
    ENV["CRYSTAL_OPTS"]?.try { |opts| Process.parse_arguments(opts) }
  rescue ex
    raise Error.new("Failed to parse CRYSTAL_OPTS: #{ex.message}")
  end

  # Constructs an `OptionParser` from the given block and runs it twice, first
  # time with `CRYSTAL_OPTS`, second time with the given *options*.
  #
  # Only flags are accepted in the first run; positional arguments, invalid
  # options (where they might be treated as normal arguments), and `--` are all
  # disallowed. The option parser should not define any subcommands.
  def self.parse_with_crystal_opts(options, & : OptionParser ->)
    option_parser = OptionParser.new { |opts| yield opts }

    if crystal_opts = self.crystal_opts
      old_unknown_args = option_parser.@unknown_args
      old_invalid_option = option_parser.@invalid_option
      old_before_each = option_parser.@before_each

      option_parser.unknown_args { }
      option_parser.invalid_option { |opt| raise OptionParser::InvalidOption.new(opt) }
      option_parser.before_each do |opt|
        raise Error.new "CRYSTAL_OPTS may not contain --" if opt == "--"
      end

      option_parser.parse(crystal_opts)
      unless crystal_opts.empty?
        raise Error.new "CRYSTAL_OPTS may not contain positional arguments"
      end

      option_parser.unknown_args(&old_unknown_args) if old_unknown_args
      option_parser.invalid_option(&old_invalid_option)
      if old_before_each
        option_parser.before_each(&old_before_each)
      else
        option_parser.before_each { }
      end
    end

    option_parser.parse(options)
    option_parser
  end

  private def parse_with_crystal_opts(& : OptionParser ->)
    option_parser = Command.parse_with_crystal_opts(@options) { |opts| yield opts }
    # The thread limit is final once the options are read.
    if compiler = @compiler
      limit_worker_threads(compiler)
    end
    option_parser
  end

  private def new_compiler
    compiler = Compiler.new
    # The thread limit of CRYSTAL_BUILD_THREADS; --threads, read after this,
    # takes precedence.
    if thread_limit_text = ENV["CRYSTAL_BUILD_THREADS"]?.presence
      compiler.n_threads = thread_limit_from!(thread_limit_text, "CRYSTAL_BUILD_THREADS")
    end
    compiler.codegen_worker_executable = @codegen_worker_executable
    @compiler = compiler
  end

  # The thread limit *text* gives (see `Compiler.thread_limit_from?`); a
  # usage error naming *source* for anything but a whole number of at
  # least 1.
  private def thread_limit_from!(text : String, source : String) : Int32
    Compiler.thread_limit_from?(text) ||
      abort!("invalid #{source}: #{text.inspect} (give a whole number of threads, at least 1)", :USAGE_ERROR)
  end

  # Cuts the scheduler's threads to the thread limit (`Compiler#n_threads`),
  # so the limit caps the threads that work and not only the jobs handed to
  # them. Never adds threads.
  private def limit_worker_threads(compiler : Compiler) : Nil
    {% if Fiber.has_constant?(:ExecutionContext) %}
      default_context = Fiber::ExecutionContext.default
      default_context.resize(compiler.n_threads) if compiler.n_threads < default_context.capacity
    {% end %}
  end
end
