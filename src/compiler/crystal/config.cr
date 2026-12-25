require "./codegen/target"

module Crystal
  module Config
    class_property path : String = {{env("CRYSTAL_CONFIG_PATH") || ""}}

    # Read the live process environment at each invocation. Watch builds
    # in the same compiler can supply different macro inputs.
    class_getter process_environment : ENV.class = ENV

    # The process value observed by a macro or a build setting. An empty
    # value and a missing variable are distinct compiler inputs.
    def self.environment_value(key : String) : String?
      process_environment[key]?
    end

    def self.version
      {{ read_file("#{__DIR__}/../../VERSION").chomp }}
    end

    def self.description
      String.build do |io|
        io << "Crystal " << version
        io << " [" << build_commit << "]" if build_commit
        io << " (" << date << ")" unless date.empty?

        io << "\n\nThe compiler was not built in release mode." unless release_mode?

        io << "\n\nLLVM: " << llvm_version
        io << "\nDefault target: " << host_target
        io << "\n"
      end
    end

    # The version of LLVM this compiler uses. Under `-Dwithout_llvm`
    # (frontend-only builds) no LLVM is linked, so the value is baked at
    # build time from `CRYSTAL_CONFIG_LLVM_VERSION` (the version exposed to
    # user code via the `Crystal::LLVM_VERSION` predefined constant).
    def self.llvm_version : String
      {% if flag?(:without_llvm) %}
        {{ env("CRYSTAL_CONFIG_LLVM_VERSION") || "0.0.0 (without_llvm)" }}
      {% else %}
        LLVM.version
      {% end %}
    end

    def self.build_commit
      sha = {{ env("CRYSTAL_CONFIG_BUILD_COMMIT") || "" }}
      sha = nil if sha.empty?

      sha
    end

    def self.date
      source_date_epoch = {{ (t = env("SOURCE_DATE_EPOCH")) && !t.empty? ? t.to_i : nil }}
      if source_date_epoch
        Time.unix(source_date_epoch).to_s("%Y-%m-%d")
      else
        ""
      end
    end

    def self.release_mode?
      {{ flag?(:release) }}
    end

    def self.exec_path
      ENV.fetch("CRYSTAL_EXEC_PATH") do
        executable_path = Process.executable_path || return
        File.dirname(executable_path)
      end
    end

    @@host_target : Crystal::Codegen::Target?

    def self.host_target : Crystal::Codegen::Target
      @@host_target ||= begin
        # Under -Dwithout_llvm there is no host triple autodetection: the
        # target must be baked in at build time via CRYSTAL_CONFIG_TARGET.
        default_triple =
          {% if flag?(:without_llvm) %}
            {{ env("CRYSTAL_CONFIG_TARGET") || raise("CRYSTAL_CONFIG_TARGET must be set when building with -Dwithout_llvm") }}
          {% else %}
            {{env("CRYSTAL_CONFIG_TARGET")}} || LLVM.default_target_triple
          {% end %}
        target = Crystal::Codegen::Target.new(default_triple)

        if target.linux?
          # The statically linked linux binary runs as well on linux-gnu as
          # on linux-musl, but the default target needs to match the C
          # library used on the current system.
          # This can be automatically detected from the output of `ldd --version`
          # in order to use the appropriate environment target.
          default_libc = target.gnu? ? "-gnu" : "-musl"

          target = Crystal::Codegen::Target.new(target.to_s.sub(default_libc, "-#{linux_runtime_libc}"))
        end

        if target.macos?
          # By default, LLVM infers the target macOS SDK version from the host
          # version detected in `LLVM.default_target_triple`, and independently
          # Clang will infer a different one from several options: `-target`,
          # `-mtargetos`, `-mmacosx-version-min`, `$MACOSX_DEPLOYMENT_TARGET`,
          # `-isysroot`, then finally the LLVM default (see
          # https://github.com/llvm/llvm-project/blob/5f58f3dda8b17f664a85d4e5e3c808edde41ff46/clang/lib/Driver/ToolChains/Darwin.cpp#L2293-L2378
          # for details). If the one we use is higher than the linker's, each
          # object file being linked will produce a warning:
          #
          # > ld: warning: object file (...o0.o) was built for newer macOS version (15.0) than being linked (11.0)
          #
          # We have to match our SDK version with that of the linker. As long as
          # we are not passing any of those command-line options to Clang in
          # `Crystal::Compiler#linker_command`, the only override we need to
          # handle ourselves is the environment variable one.
          #
          # Note that other platforms (e.g. iOS, tvOS) use different environment
          # variables!
          if min_version = ENV["MACOSX_DEPLOYMENT_TARGET"]?
            triple = "#{target.architecture}-#{target.vendor}-macosx#{min_version}"
            target = Crystal::Codegen::Target.new(triple)
          elsif target.environment.starts_with?("darwin") && (product_version = macos_product_version)
            # LLVM derives the version from the Darwin kernel version and
            # gets it wrong for releases it predates: LLVM 21 reads Darwin
            # 27.2 (macOS 27.2) as macOS 28.0. The running system's version
            # is the right one; the link passes it on as
            # `-mmacosx-version-min` (`Compiler#linker_command`).
            triple = "#{target.architecture}-#{target.vendor}-macosx#{product_version}"
            target = Crystal::Codegen::Target.new(triple)
          end
        end

        target
      end
    end

    # The major and minor version of the running macOS (for example
    # `"27.2"`), read from its `SystemVersion.plist`, or `nil`.
    def self.macos_product_version : String?
      plist = File.read("/System/Library/CoreServices/SystemVersion.plist")
      plist.match(/<key>ProductVersion<\/key>\s*<string>(\d+\.\d+)/).try(&.[1])
    rescue File::Error
      nil
    end

    def self.linux_runtime_libc
      {% if flag?(:wasm32) %}
        "gnu" # WASI has no subprocesses to ask (the same guard as fork PR 428)
      {% else %}
        ldd_version = String.build do |io|
          Process.run("ldd", {"--version"}, output: io, error: io)
        rescue
          # In case of an error (eg. `ldd` not available), we assume it's gnu.
          return "gnu"
        end

        # Generally, `ldd --version` should print `musl`.
        # But there is a bug in alpine 3.10 which breaks `ldd --version`.
        # But detection still works with `-musl`, and it doesn't do harm in other
        # cases.
        if ldd_version.starts_with?("musl") || ldd_version.includes?("-musl")
          "musl"
        else
          "gnu"
        end
      {% end %}
    end

    def self.library_path
      {{env("CRYSTAL_CONFIG_LIBRARY_PATH") || ""}}
    end
  end
end
