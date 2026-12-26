# crystal: strict

module Crystal
  class FrontendIncrementalSession
    # Only this producer can publish reusable evidence. Attempts are counted
    # at interpreter boundaries, before dispatch into the recording methods.
    class CheckedSourceRecord < InferReuse::SourceRecord
      @completed = 0_u64
      @run_by_input = {} of Program::MacroProgramRun => ProgramRun

      # Records an ordered lookup, including successful empty matches.
      @[Override]
      def add_require(filename : String, relative_to : String?, list_of_found_files : Array(String)?) : Nil
        super
        last = list_of_requires.last?
        complete(!last.nil? && last.filename == filename && last.relative_to == relative_to && last.list_of_found_files == list_of_found_files)
      end

      # Checks that repeated invocations agree on successful output.
      @[Override]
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
      @[Override]
      def add_env_read(name : String, value : String?) : Nil
        super
        complete(env_value_by_name.has_key?(name) && env_value_by_name[name] == value)
      end

      # Records exact bytes or an explicit missing file.
      @[Override]
      def add_file_read(filename : String, content : String?) : Nil
        super
        complete(content_by_read_file.has_key?(filename) && content_by_read_file[filename] == content)
      end

      # Checks the result of an existence test, including false.
      @[Override]
      def add_file_check(filename : String, exists : Bool) : Nil
        super
        complete(existence_by_checked_file.has_key?(filename) && existence_by_checked_file[filename] == exists)
      end

      # Requires a successful, consistent command result.
      @[Override]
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
  end
end
