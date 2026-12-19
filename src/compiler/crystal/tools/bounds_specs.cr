require "json"
require "option_parser"
require "./bounds_specs/*"

class Crystal::Command
  private def bounds_specs : Nil
    output = schema_path = nil
    OptionParser.parse(@options) do |opts|
      opts.banner = "Usage: crystal tool bounds-specs FILE [-o FILE_spec.cr] [--openapi FILE.json]\nSpecify at least one of -o or --openapi."
      opts.on("-o FILE", "--output=FILE", "Write executable specs to a new file") do |value|
        abort! "specify only one spec destination", :USAGE_ERROR if output
        output = bounds_destination(value)
      end
      opts.on("--openapi=FILE", "Write OpenAPI 3.1 schema fragments to a new file") do |value|
        abort! "specify only one schema destination", :USAGE_ERROR if schema_path
        schema_path = bounds_destination(value)
      end
      opts.on("-h", "--help", "Show this message") { STDOUT.puts opts; exit }
    end

    abort! "expected one Crystal source file", :USAGE_ERROR unless options.size == 1
    abort! "specify -o or --openapi", :USAGE_ERROR unless output || schema_path
    abort! "choose distinct outputs", :USAGE_ERROR if output && output == schema_path
    [output, schema_path].compact.each do |path|
      abort! "output already exists: #{path}", :USAGE_ERROR if File.exists?(path, follow_symlinks: false)
    end

    input = File.expand_path(options.first)
    abort! "expected a Crystal source file: #{input}", :USAGE_ERROR unless File.file?(input)
    input = File.realpath(input)
    [output, schema_path].compact.map { |path| File.dirname(path) }.uniq!.each do |directory|
      BoundsSpecs::OutputFolder.new(directory).check_hard_links
    end
    # Requiring the input once also works for files already in the prelude.
    source = Compiler::Source.new("#{input}.bounds", %(require #{"./#{File.basename(input)}".inspect}))
    # The whole semantic pass, as `build --no-codegen` runs it: the tool
    # refuses what a build refuses, and the program can then type the calls
    # the generated spec makes.
    program = new_compiler.semantic(source).program
    # A method made by a macro or `{% if %}` counts where it was expanded.
    methods = program.list_of_bounded_methods.select do |method|
      expanded = method.location.try(&.expanded_location)
      !expanded.nil? && expanded.filename == input && !method.next
    end
    abort! "no @[Bounds] methods in #{input}", :USAGE_ERROR if methods.empty?

    generator = BoundsSpecs::Generator.new(program, methods)
    contents = {} of String => String
    if path = output
      relative = ::Path.new(input).relative_to(File.dirname(path)).to_posix
      contents[path] = generator.specs("./#{relative}")
      generator.check_written_calls
    end
    if path = schema_path
      contents[path] = generator.schemas.to_pretty_json + "\n"
    end
    publish_bounds_outputs(contents)
  rescue ex : IO::Error | BoundsSpecs::Error
    abort! ex.message, :CODE_ERROR
  end

  # Writes every output to a new file beside its destination, then links
  # each into place; linking fails if another writer won the race. When any
  # step fails, removes the destinations this run linked and every staged
  # file, so a failed run leaves each directory as it was. A staged file
  # has a fixed-length name (`.bounds-XXXXXXXX.tmp`), so every destination
  # name the directory accepts can be staged beside it, and it is created
  # exclusively, so no file already there is touched. Outputs get the
  # permissions of any new file (0666 less the umask).
  private def publish_bounds_outputs(contents : Hash(String, String)) : Nil
    staged_path_by_destination = {} of String => String
    list_of_linked = [] of String
    permissions = new_file_permissions
    begin
      contents.each do |path, text|
        File.tempfile(".bounds-", ".tmp", dir: File.dirname(path)) do |file|
          staged_path_by_destination[path] = file.path
          file << text
        end
        File.chmod(staged_path_by_destination[path], permissions)
      end
      staged_path_by_destination.each do |path, staged|
        File.link(staged, path)
        list_of_linked << path
      end
    rescue ex : IO::Error
      # A name that differs only in case or normalization can name an output
      # linked earlier in this run; it is still this run's file.
      list_of_linked.each do |path|
        File.delete(path) if File.same?(path, staged_path_by_destination[path])
      rescue File::Error
        # Already gone, or replaced by another writer: not this run's file.
      end
      raise ex
    ensure
      staged_path_by_destination.each_value { |staged| File.delete?(staged) }
    end
  end

  # The permissions `File.open` gives a new file: 0666 less the umask.
  private def new_file_permissions : File::Permissions
    {% if flag?(:unix) %}
      mask = LibC.umask(0o022)
      LibC.umask(mask)
      File::Permissions.new(0o666 & ~mask.to_i32)
    {% else %}
      File::Permissions.new(0o666)
    {% end %}
  end

  # Resolve directory aliases before comparing destinations or linking
  # either output. The final component must remain a new directory entry.
  private def bounds_destination(value : String) : String
    abort! "expected an output path", :USAGE_ERROR if value.blank?
    path = File.expand_path(value)
    directory = File.dirname(path)
    abort! "missing output directory: #{directory}", :USAGE_ERROR unless File.directory?(directory)
    File.join(File.realpath(directory), File.basename(path))
  end
end
