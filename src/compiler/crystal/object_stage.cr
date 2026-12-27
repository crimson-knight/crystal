require "json"
require "./codegen_worker_pool"

module Crystal
  class Compiler
    # The end of a build, from the object files to the linked executable,
    # run by a compiler process that holds nothing else.
    #
    # Once IR generation has written every module to its bitcode file, the
    # compiler no longer needs anything it has in memory: what is left is
    # building object files in worker processes, linking, and `dsymutil`.
    # It writes that work down as a `Handoff` and replaces its own process
    # image with `crystal internal-object-stage <handoff file>`, which returns
    # all of its memory to the system at once, before the workers start. The
    # new image has the same process id, prints the rest of `--stats` and
    # `--progress`, reports the warnings, and exits with the build's status.
    class ObjectStage
      # The hidden subcommand of the compiler binary that runs this stage.
      COMMAND = "internal-object-stage"

      # The stage of the build that starts before the handoff and ends after it.
      STAGE_NAME = "Codegen (bc+obj)"

      # Seconds from the start of the split until the partition finished
      # loading and until its object was ready. Loading includes bitcode
      # serialization and BLAKE3 hashing even with --no-cache. Only a
      # straight-through build skips both. Optimization and emission are
      # durations in seconds (zero for a step the partition skipped).
      record PartitionTiming, read_seconds : Float64, optimize_seconds : Float64,
        emit_seconds : Float64, finished_seconds : Float64 do
        include JSON::Serializable
      end

      # What `--stats` tells about one compilation unit.
      struct UnitSummary
        include JSON::Serializable

        getter original_name : String
        getter bitcode_name : String
        getter? reused_previous_compilation : Bool

        # Whether the hash of the unit's bitcode decided that, without
        # reading the cached bitcode.
        getter? decided_by_bitcode_hash : Bool = false

        # How many release partitions the unit was compiled as (see
        # `Compiler#release_partitions?`), 0 for a unit that was not
        # partitioned, and how many of them kept their earlier object.
        getter partition_count : Int32 = 0
        getter reused_partition_count : Int32 = 0

        # The timings of each release partition, how long the functions
        # were simplified before the split, and how long the split took.
        getter list_of_partition_timings : Array(PartitionTiming) = [] of PartitionTiming
        getter partition_split_seconds : Float64 = 0.0
        getter partition_simplification_seconds : Float64 = 0.0
        # How many partitions were optimized at the same time, the size of
        # the program's bitcode they were split from, and the compiler's
        # footprint when they started.
        getter partition_worker_count : Int32 = 0
        getter partition_bitcode_bytesize : Int64 = 0_i64
        getter partition_footprint_bytes : Int64 = 0_i64

        def initialize(@original_name, @bitcode_name, @reused_previous_compilation, @decided_by_bitcode_hash = false,
                       @partition_count = 0, @reused_partition_count = 0,
                       @list_of_partition_timings = [] of PartitionTiming,
                       @partition_split_seconds = 0.0, @partition_simplification_seconds = 0.0,
                       @partition_worker_count = 0, @partition_bitcode_bytesize = 0_i64,
                       @partition_footprint_bytes = 0_i64)
        end
      end

      # Everything the end of the build needs from the compiler that
      # generated the IR.
      struct Handoff
        include JSON::Serializable

        # The object files to build, and how.
        getter worker_executable : String
        getter settings : CodegenWorker::Settings
        getter list_of_jobs : Array(CodegenWorker::Job)
        getter thread_count : Int32
        getter memory_budget_bytes : Int64

        # The link, run from `output_directory`, and what follows it.
        getter linker_name : String
        getter linker_command : String
        getter list_of_linker_arguments : Array(String)?

        # What the link record keeps of this link (see `LinkRecord`).
        getter link_record_command : String?
        getter list_of_object_names : Array(String) = [] of String
        getter list_of_hash_record_names : Array(String) = [] of String
        getter output_directory : String
        getter output_filename : String
        getter? writes_dwarf_companion : Bool
        getter? cleans_cache_directory : Bool

        # The open, locked `compiler.lock` of the output directory, inherited
        # by the new process image so the build stays locked throughout.
        getter lock_file_descriptor : Int32?

        # How the build reports: the stage under way, the reports that were
        # ready before the handoff, and the warnings.
        getter? verbose : Bool
        getter? color : Bool
        getter? stats : Bool
        getter? progress : Bool
        getter stage_number : Int32
        getter stage_started_at_unix_ms : Int64
        getter stage_progress : Int32
        getter stage_progress_total : Int32
        getter list_of_unit_summaries : Array(UnitSummary)
        getter stats_report_before_codegen : String
        getter stats_report_after_codegen : String

        # Carries the same request through the worker handoff.
        @[JSON::Field(emit_null: false)]
        getter parse_generation : String? = nil

        # The incremental cache of this build, written under a pending name:
        # it becomes the cache once the executable is linked.
        getter pending_incremental_cache_filename : String?
        getter list_of_warnings : Array(String)
        getter? error_on_warnings : Bool

        # Patched objects to compare with the fresh ones once the objects
        # are built (see `LinePatch::Verification`).
        getter list_of_line_patch_checks : Array(LinePatch::Verification::Check) = [] of LinePatch::Verification::Check

        def initialize(*, @worker_executable, @settings, @list_of_jobs, @thread_count, @memory_budget_bytes,
                       @linker_name, @linker_command, @list_of_linker_arguments, @output_directory,
                       @output_filename, @writes_dwarf_companion, @cleans_cache_directory,
                       @lock_file_descriptor, @verbose, @color, @stats, @progress, @stage_number,
                       @stage_started_at_unix_ms, @stage_progress, @stage_progress_total,
                       @list_of_unit_summaries, @stats_report_before_codegen, @stats_report_after_codegen,
                       @pending_incremental_cache_filename, @list_of_warnings, @error_on_warnings,
                       @list_of_line_patch_checks = [] of LinePatch::Verification::Check,
                       @link_record_command = nil, @list_of_object_names = [] of String,
                       @list_of_hash_record_names = [] of String, @parse_generation = nil)
        end

        # A compiler that builds objects, links and reports as the one this
        # handoff was written by.
        def to_compiler : Compiler
          compiler = settings.to_compiler
          compiler.parse_generation = @parse_generation
          compiler.verbose = verbose?
          compiler.color = color?
          compiler.cleanup = cleans_cache_directory?
          compiler.codegen_worker_memory_budget_bytes = memory_budget_bytes
          compiler.warnings.infos = list_of_warnings
          compiler.warnings.error_on_warnings = error_on_warnings?
          compiler
        end
      end

      # Reads the handoff the compiler wrote to *handoff_filename* and removes
      # the file.
      def self.read_handoff(handoff_filename : String) : Handoff
        handoff = File.open(handoff_filename) { |file| Handoff.from_json(file) }
        File.delete?(handoff_filename)
        handoff
      rescue ex : IO::Error | JSON::ParseException
        raise CompilerError.new("can't read the object stage handoff `#{handoff_filename}`: #{ex.message}")
      end

      @build_lock : IO::FileDescriptor?

      def initialize(@handoff : Handoff, @compiler : Compiler, @progress_tracker : ProgressTracker)
      end

      # Builds the object files, links, writes the debug companion, and
      # prints the reports of the build.
      def perform : Nil
        keep_build_lock
        @progress_tracker.stats = @handoff.stats?
        @progress_tracker.progress = @handoff.progress?
        @compiler.progress_tracker = @progress_tracker

        workers_started_at = Time.instant
        build_object_files
        workers_seconds = (Time.instant - workers_started_at).total_seconds
        @compiler.verify_line_patches(@handoff.list_of_line_patch_checks)
        @compiler.link_object_files(@handoff.linker_name, @handoff.linker_command,
          @handoff.list_of_linker_arguments, @handoff.output_filename, @handoff.output_directory,
          @handoff.link_record_command, @handoff.list_of_object_names, @handoff.list_of_hash_record_names)
        write_dwarf_companion
        keep_incremental_cache
        CacheDir.instance.cleanup if @handoff.cleans_cache_directory?

        @progress_tracker.clear
        if @handoff.stats?
          print @handoff.stats_report_before_codegen
          @compiler.print_codegen_stats(@handoff.list_of_unit_summaries)
          puts " - object files were built and linked by a compiler process of their own (object stage handoff)"
          puts " - object stage, from its start to the last object file: #{workers_seconds.round(2)} s"
          print @handoff.stats_report_after_codegen
        end
      end

      private def keep_build_lock : Nil
        lock_file_descriptor = @handoff.lock_file_descriptor
        return unless lock_file_descriptor

        build_lock = IO::FileDescriptor.new(lock_file_descriptor)
        build_lock.close_on_exec = true
        @build_lock = build_lock
      end

      private def build_object_files : Nil
        stage_started_at = Time.unix_ms(@handoff.stage_started_at_unix_ms)
        @progress_tracker.resume_stage(STAGE_NAME,
          stage_number: @handoff.stage_number, started_at: stage_started_at,
          stage_progress: @handoff.stage_progress, stage_progress_total: @handoff.stage_progress_total) do
          @compiler.build_objects_in_workers(@handoff.list_of_jobs, @handoff.thread_count, @handoff.worker_executable)
        end
      end

      # The executable is linked: the cache written before the handoff
      # describes it from now on.
      private def keep_incremental_cache : Nil
        pending_incremental_cache_filename = @handoff.pending_incremental_cache_filename
        return unless pending_incremental_cache_filename
        # Writing the cache is best effort: without the file, the next build
        # compares against the previous cache and compiles again.
        return unless File.exists?(pending_incremental_cache_filename)

        directory = File.dirname(pending_incremental_cache_filename)
        destination = File.join(directory, IncrementalCache::CACHE_FILENAME)
        if generation = @handoff.parse_generation
          LinkRecord.with_output_lock(@handoff.output_filename) do
            if ParseInputs.publish?(directory, generation)
              File.rename(pending_incremental_cache_filename, destination)
            else
              File.delete?(pending_incremental_cache_filename)
            end
          end
        else
          File.rename(pending_incremental_cache_filename, destination)
        end
      end

      private def write_dwarf_companion : Nil
        {% if flag?(:darwin) %}
          File.delete?("#{@handoff.output_filename}.dwarf")
          @compiler.run_dsymutil(@handoff.output_filename) if @handoff.writes_dwarf_companion?
        {% end %}
      end
    end
  end
end
