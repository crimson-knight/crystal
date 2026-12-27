# crystal: strict

require "json"

module Crystal
  # What the frontend needs to know about a target that it cannot ask the
  # machine it runs on: the target triple, flags the target's builds always
  # define, and the output of the shell commands the target's std library runs
  # at macro time (for example `pkg-config bdw-gc --modversion`).
  #
  # A profile is recorded once on a machine of the target's kind (see
  # `scripts/record_target_profile.rb`) and shipped beside the bundled std
  # library, so a WASI or browser build can type check for macOS or Linux.
  struct FrontendTargetProfile
    include JSON::Serializable

    getter target : String
    getter list_of_flags : Array(String) = [] of String
    getter macro_shell_answers_by_command : Hash(String, String) = {} of String => String

    # A profile with just a target starts with independent empty flag and
    # command collections.
    def initialize(
      @target : String,
      @list_of_flags : Array(String) = [] of String,
      @macro_shell_answers_by_command : Hash(String, String) = {} of String => String,
    )
    end

    # Checks the normalized architecture before the frontend asks for the
    # pointer and size widths defined by `Codegen::Target`.
    def self.checked_target(triple : String) : Codegen::Target
      target = Codegen::Target.new(triple)
      unless target.architecture.in?("aarch64", "x86_64", "arm", "i386", "wasm32", "avr")
        raise Codegen::Target::Error.new("unsupported target architecture: #{target.architecture}")
      end
      target
    end

    # Configures a fresh program after selecting its target. With no explicit
    # paths, the project lib and each lib search root are dependency paths.
    # Explicit paths replace both defaults, as in the native command.
    def self.configure_warnings(program : Program, list_of_excluded_warning_paths : Array(String)) : Nil
      # Expanding an empty path would hide warnings across the whole project.
      if list_of_excluded_warning_paths.any?(&.empty?)
        raise Crystal::Error.new("warning exclusion path must not be empty")
      end

      warnings = program.warnings
      if list_of_excluded_warning_paths.empty?
        warnings.exclude_lib_path = true
        program.crystal_path.entries.each do |entry|
          root = File.expand_path(entry)
          warnings.exclude_path(root) if File.basename(root) == "lib"
        end
      else
        warnings.exclude_lib_path = false
        list_of_excluded_warning_paths.each { |path| warnings.exclude_path(path) }
      end
    end

    def self.load(path : String) : self
      from_json(File.read(path))
    end

    def apply(program : Program) : Nil
      program.flags.concat(list_of_flags)
      program.macro_shell_answers_by_command = macro_shell_answers_by_command
    end
  end
end
