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

      # When a release partition's bitcode was read (counted from the start
      # of the split), how many seconds its optimization and its emission
      # took (0 for a step it did not need), and when its object was done.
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

      # Release-partition compilation state handed across `Process.exec` when
      # simplifying, splitting, or optimizing a single-module release build
      # alongside the previous stage's heap and retained allocator pages would
      # push resident memory past the RAM ceiling.
      record ReleasePartitionsJob,
        part_count : Int32,
        release_partition_workers : Int32?,
        memory_budget_bytes : Int64?,
        memory_budget_explicit : Bool,
        bc_flags_changed : Bool,
        no_cache : Bool,
        incremental : Bool,
        strips_private_symbols : Bool,
        unoptimized_bitcode_filename : String? = nil,
        bitcode_bytesize : Int64 = 0_i64,
        simplification_seconds : Float64 = 0.0,
        split_seconds : Float64 = 0.0,
        list_of_input_filenames : Array(String) = [] of String do
        include JSON::Serializable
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
        property release_partitions_job : ReleasePartitionsJob? = nil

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
        # Whether dsymutil runs in the background (see
        # `Compiler#start_dsymutil_in_background`).
        getter? writes_dwarf_companion_in_background : Bool = false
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
                       @writes_dwarf_companion_in_background = false,
                       @link_record_command = nil, @list_of_object_names = [] of String,
                       @list_of_hash_record_names = [] of String,
                       @release_partitions_job : ReleasePartitionsJob? = nil)
        end

        # A compiler that builds objects, links and reports as the one this
        # handoff was written by.
        def to_compiler : Compiler
          compiler = settings.to_compiler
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
      @kept_every_partition = false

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

        strips_private_symbols = @handoff.release_partitions_job.try(&.strips_private_symbols) || false
        link_skipped = false
        if @kept_every_partition && (job = @handoff.release_partitions_job) && job.incremental && !job.no_cache &&
           (link_command = @handoff.link_record_command)
          LinkRecord.with_output_lock(@handoff.output_filename) do
            if (link_record = LinkRecord.read?(@handoff.output_directory)) &&
               link_record.describes_link?(@handoff.output_directory, @handoff.output_filename, link_command,
                 @handoff.list_of_object_names, @handoff.list_of_hash_record_names)
              link_skipped = true
              @progress_tracker.stage("Codegen (linking)") { }
            end
          end
        end

        unless link_skipped
          @compiler.link_object_files(@handoff.linker_name, @handoff.linker_command,
            @handoff.list_of_linker_arguments, @handoff.output_filename, @handoff.output_directory,
            @handoff.link_record_command, @handoff.list_of_object_names, @handoff.list_of_hash_record_names,
            strips_private_symbols: strips_private_symbols)
        end
        write_dwarf_companion(linked: !link_skipped)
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
          if job = @handoff.release_partitions_job
            build_release_partitions(job)
          else
            @compiler.build_objects_in_workers(@handoff.list_of_jobs, @handoff.thread_count, @handoff.worker_executable)
          end
        end
      end

      private def build_release_partitions(job : ReleasePartitionsJob) : Nil
        @compiler.release!
        @compiler.n_threads = @handoff.thread_count
        @compiler.release_partition_workers = job.release_partition_workers
        @compiler.no_cache = job.no_cache
        @compiler.incremental = job.incremental
        if budget_bytes = job.memory_budget_bytes
          MemoryBudget.new(budget_bytes).apply(@compiler, explicit: job.memory_budget_explicit)
        end

        unit = if raw_filename = job.unoptimized_bitcode_filename
                 parsed_module = load_handed_off_unoptimized_module(raw_filename)
                 candidate_unit = CompilationUnit.new(@compiler, Program.new, "", parsed_module, @handoff.output_directory, job.bc_flags_changed, job.part_count)
                 if split_job = candidate_unit.simplify_and_split_handed_off_module(job)
                   hand_off_split_partitions(split_job)
                   candidate_unit.compile_handed_off_partitions(split_job)
                 end
                 candidate_unit
               else
                 split_unit = CompilationUnit.new(@compiler, Program.new, "", nil, @handoff.output_directory, job.bc_flags_changed, job.part_count)
                 split_unit.compile_handed_off_partitions(job)
                 split_unit
               end

        @kept_every_partition = unit.kept_every_partition?
        @handoff.list_of_unit_summaries[0] = unit.summary unless @handoff.list_of_unit_summaries.empty?
        @progress_tracker.stage_progress += 1
      end

      private def load_handed_off_unoptimized_module(raw_filename : String) : LLVM::Module
        ReleasePartitionScratch.track(raw_filename)
        raw_context = LLVM::Context.new
        raw_buffer = begin
          LLVM::MemoryBuffer.from_file(raw_filename)
        rescue ex
          raw_context.dispose
          ReleasePartitionScratch.delete(raw_filename)
          raise ex
        end
        begin
          LLVM::Module.parse(raw_buffer, raw_context)
        rescue ex
          raw_context.dispose
          raise ex
        ensure
          raw_buffer.dispose
          ReleasePartitionScratch.delete(raw_filename)
        end
      end

      # Replaces this process image a second time after simplifying and
      # splitting a large module when the C allocator retains empty regions from
      # the whole-program `LLVM::Context` (macOS `xzone malloc`). Returns only
      # when `Process.exec` fails, in which case compilation continues here.
      private def hand_off_split_partitions(split_job : ReleasePartitionsJob) : Nil
        {% unless flag?(:win32) || flag?(:wasm32) %}
          @handoff.release_partitions_job = split_job
          handoff_filename = File.join(@handoff.output_directory, "object-stage-handoff.json")
          File.write(handoff_filename, @handoff.to_json)
          if build_lock = @build_lock
            build_lock.close_on_exec = false
          end
          STDOUT.flush
          STDERR.flush
          begin
            Process.exec(@handoff.worker_executable, [COMMAND, handoff_filename])
          rescue IO::Error
            if build_lock = @build_lock
              build_lock.close_on_exec = true
            end
            File.delete?(handoff_filename)
          end
        {% end %}
      end

      # The executable is linked: the cache written before the handoff
      # describes it from now on.
      private def keep_incremental_cache : Nil
        pending_incremental_cache_filename = @handoff.pending_incremental_cache_filename
        return unless pending_incremental_cache_filename
        # Writing the cache is best effort: without the file, the next build
        # compares against the previous cache and compiles again.
        return unless File.exists?(pending_incremental_cache_filename)

        File.rename(pending_incremental_cache_filename,
          File.join(File.dirname(pending_incremental_cache_filename), IncrementalCache::CACHE_FILENAME))
      end

      private def write_dwarf_companion(*, linked : Bool = true) : Nil
        {% if flag?(:darwin) %}
          dwarf_filename = "#{@handoff.output_filename}.dwarf"
          File.delete?(dwarf_filename) if linked
          return unless @handoff.writes_dwarf_companion?
          return if !linked && File.exists?(dwarf_filename)
          if @handoff.writes_dwarf_companion_in_background?
            @compiler.start_dsymutil_in_background(@handoff.output_filename, @build_lock)
          else
            @compiler.run_dsymutil(@handoff.output_filename)
          end
        {% end %}
      end
    end
  end
end
