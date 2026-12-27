# Implementation of the `crystal spec` command
#
# This ends up compiling and running some or all files
# inside the `spec` directory of the current project, passing
# `--location file:line` if line numbers were specified.
#
# The spec framework is chosen by the files inside the `spec`
# directory, which usually is just `require "spec"` but could
# be anything else (for example the `minitest` shard).

# Gain access to OptionParser for spec runner to include it in the usage
# instructions.
require "./spec_arguments"

class Crystal::Command
  private def spec
    compiler = new_compiler
    link_flags = [] of String
    before_dash = [] of String
    after_dash = [] of String
    parse_with_crystal_opts do |opts|
      opts.banner = "Usage: crystal spec [options] [files] [-- runtime_options]\n\nOptions:"
      setup_simple_compiler_options compiler, opts

      opts.on("-h", "--help", "Show this message") do
        puts opts
        puts

        # Short flag `-p` might collied with the same parser flag (short for `--progress`),
        # so we don't show it here. It still works when passed as an explicit argument to the
        # runner process (e.g. `crystal spec -- -p`).
        runtime_options = Spec::CLI.new.build_option_parser(without_p: true)
        runtime_options.banner = "Runtime options (passed to spec runner):"
        puts runtime_options
        exit
      end

      opts.on("--link-flags FLAGS", "Additional flags to pass to the linker") do |some_link_flags|
        link_flags << some_link_flags
      end

      opts.unknown_args do |before, after|
        before_dash = before
        after_dash = after
      end
    end

    compiler.link_flags = link_flags.join(' ') unless link_flags.empty?

    apply_straight_through_setting(compiler)

    # The specs run right away: keep file and line numbers in their backtraces.
    compiler.dsymutil = true if compiler.dsymutil.nil?

    filenames, runtime_options = SpecArguments.split_targets(before_dash) { |path| Dir.exists?(path) }

    locations = [] of {String, String}

    if filenames.empty?
      target_filenames = Dir["spec/**/*_spec.cr"]
    else
      target_filenames = [] of String
      filenames.each do |filename|
        if filename =~ /\A(.+?)\:(\d+)\Z/
          file, line = $1, $2
          unless File.file?(file)
            abort! "'#{file}' is not a file", :USAGE_ERROR
          end
          target_filenames << file
          locations << {file, line}
        else
          if Dir.exists?(filename)
            begin
              Dir.open(filename) { } # `Dir.[]` skips a directory it cannot read
              dir_filenames = Dir.cd(filename) { Dir["**/*_spec.cr"] }
            rescue ex : File::Error
              abort! ex.message, :USAGE_ERROR
            end
            if dir_filenames.empty?
              abort! "'#{filename}' contains no spec files", :USAGE_ERROR
            end
            target_filenames.concat dir_filenames.map { |file| File.join(filename, file) }
          elsif File.file?(filename)
            target_filenames << filename
          else
            abort! "'#{filename}' is not a file", :USAGE_ERROR
          end
        end
      end
    end

    if target_filenames.size == 1
      if locations.size == 1
        # This is in case other spec runners use `-l`, we keep compatibility
        runtime_options << "-l" << locations.first[1]
      end
    else
      locations.each do |(file, line)|
        runtime_options << "--location" << "#{file}:#{line}"
      end
    end

    unless @color
      runtime_options << "--no-color"
    end

    runtime_options.concat(after_dash)

    source_filename = File.expand_path("spec")

    source = target_filenames.join('\n') do |filename|
      %(require "./#{::Path[filename].relative_to(Dir.current).to_posix.to_s.inspect_unquoted}")
    end
    # Empty discovery still needs a runner to print the zero-example summary.
    source = %(require "spec") if target_filenames.empty?
    sources = [Compiler::Source.new(source_filename, source)]

    reservation = reserve_temp_executable "spec"

    ENV["CRYSTAL_SPEC_COMPILER_BIN"] ||= if crystal_exec_path = ENV["CRYSTAL_EXEC_PATH"]?
                                           File.join(crystal_exec_path, "crystal")
                                         else
                                           Process.executable_path
                                         end

    compiler.build sources, reservation
    report_warnings
    execute reservation.path, runtime_options, error_on_exit: warnings_fail_on_exit?,
      env: {"CRYSTAL_SPEC_FLAGS" => compiler.flags.join(" ")}
  end
end
