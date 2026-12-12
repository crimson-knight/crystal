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
    # Requiring the input once also works for files already in the prelude.
    source = Compiler::Source.new("#{input}.bounds", %(require #{"./#{File.basename(input)}".inspect}))
    program = new_compiler.top_level_semantic(source).program
    methods = program.list_of_bounded_methods.select { |method| method.location.try(&.filename) == input && !method.next }
    abort! "no @[Bounds] methods in #{input}", :USAGE_ERROR if methods.empty?

    generator = BoundsSpecs::Generator.new(program, methods)
    contents = {} of String => String
    if path = output
      relative = ::Path.new(input).relative_to(File.dirname(path)).to_posix
      contents[path] = generator.specs("./#{relative}")
    end
    if path = schema_path
      contents[path] = generator.schemas.to_pretty_json + "\n"
    end
    contents.each do |path, text|
      # Linking a finished file fails if another writer won the race.
      File.tempfile(".bounds", dir: File.dirname(path)) do |file|
        file << text
        file.flush
        File.link(file.path, path)
      ensure
        file.delete
      end
    end
  rescue ex : IO::Error | BoundsSpecs::Error
    abort! ex.message, :CODE_ERROR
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
