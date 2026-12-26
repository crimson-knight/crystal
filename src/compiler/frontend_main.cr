# Frontend-only Crystal compiler entry point: parse + semantic + diagnostics.
#
# This binary never performs codegen and must be built with `-Dwithout_llvm`;
# no libLLVM symbol is referenced, so it can be linked natively without LLVM
# (verify with `otool -L`) and cross-compiled to wasm32-wasi.
#
# Build (native, macOS arm64 example):
#
#   CRYSTAL_CONFIG_TARGET=aarch64-apple-darwin \
#   CRYSTAL_CONFIG_PATH=$PWD/src \
#   CRYSTAL_CONFIG_LLVM_VERSION=21.1.8 \
#   LLVM_VERSION=21.1.8 LLVM_TARGETS=WebAssembly LLVM_LDFLAGS='' \
#   crystal build src/compiler/frontend_main.cr -o .build/crystal-frontend -Dwithout_llvm
#
# Usage:
#
#   crystal-frontend [--target TRIPLE] [--target-profile FILE] [--prelude NAME]
#                    [--exclude-warnings PATH] [--error-format text|json]
#                    [--no-color] [--stats] [--memory-limit BYTES]
#                    [--collector-off | --collector-off-below BYTES] main.cr
#
# A browser host that starts a fresh instance for every check passes
# `--collector-off`: the check makes no collection until the collector's heap
# reaches `GCTuning::COLLECTOR_OFF_CEILING_BYTES` (1 GiB), then collects with
# the wasm32 free space divisor (1) and finishes (see
# `GCTuning.turn_off_collector_until`). `--collector-off-below BYTES` names
# another ceiling, below `--memory-limit` when both are given.

{% raise "frontend_main.cr must be built with -Dwithout_llvm" unless flag?(:without_llvm) %}

require "log"
require "json"
require "option_parser"
require "./crystal/annotatable"
require "./crystal/config"
require "./crystal/error"
require "./crystal/exception"
require "./crystal/util"
require "./crystal/warnings"
require "./crystal/gc_tuning" # GCTuning (called by ProgressTracker); no LLVM inside
require "./crystal/progress_tracker"
require "./crystal/crystal_path"
require "./crystal/syntax"
require "./crystal/types"
require "./crystal/program"
require "./crystal/codegen/link"                # LinkAnnotation (referenced by types.cr); no LLVM inside
require "./crystal/codegen/cache_dir"           # CacheDir (referenced by program.cr); no LLVM inside
require "./crystal/codegen/experimental"        # ExperimentalAnnotation (referenced by semantic_visitor); no LLVM inside
require "./crystal/codegen/types"               # has_inner_pointers? etc. (used by macro methods); only type-level LLVM refs
require "./crystal/codegen/ast"                 # no_returns?, Asm#dialect etc.; only enum-level LLVM refs
require "./crystal/formatter"                   # Crystal::Formatter (used by the `debug` macro method); pure syntax, no LLVM
require "./crystal/codegen/owner_shape_sharing" # OwnerShapeSharing (read by semantic/memory_census.cr); no LLVM inside
require "./crystal/codegen/stable_numbering"    # Program#stable_numbering (read by owner_shape_sharing.cr); no LLVM inside
require "./crystal/codegen/llvm_id"             # Program#llvm_id (read by owner_shape_sharing.cr); no LLVM inside
require "./crystal/infer_reuse/source_record"   # Program#infer_reuse_record type; plain data, no LLVM inside
require "./crystal/infer_reuse/file_edit"       # InferReuse::Refusal (raised by method_listing.cr); no LLVM inside
require "./crystal/infer_reuse/method_listing"  # MethodListReplay (read by source_record.cr and the macro interpreter); no LLVM inside
require "./crystal/macros"
# IMPORTANT: semantic MUST be required before macros/* (mirroring
# src/compiler/requires.cr). The macro interpreter's overload restrictions
# reference classes defined in semantic/ast.cr (TypeNode, MacroId, ...);
# requiring macros/* first silently mis-orders overloads (dispatch falls
# through to catch-alls at compile time AND runtime). See BREAK A-1 in the
# experiment notes.
require "./crystal/semantic"
require "./crystal/macros/*"
require "./crystal/frontend/ast_depth"
require "./crystal/frontend/type_layout"
require "./crystal/frontend/patches"
require "./crystal/frontend/target_profile"
require "./crystal/frontend/memory_limit"

Log.setup_from_env(default_level: :warn, default_sources: "crystal.*")

module Crystal
  module FrontendMain
    MAX_AST_DEPTH = FrontendAstDepth::MAX_AST_DEPTH

    # Checks the entry point with the same limit as a required file or macro.
    def self.check_ast_depth(root : ASTNode, filename : String) : Nil
      FrontendAstDepth.check(root, filename)
    end

    # Parses one check, validates its size options and runs the frontend.
    def self.run(args : Array(String) = ARGV) : Nil
      GCTuning.configure_from_env
      target = nil
      prelude = "prelude"
      error_format = "text"
      color = true
      stats = false
      defines = [] of String
      filenames = [] of String
      profile_path = nil
      memory_limit_text = nil
      collector_off_ceiling_text = nil
      record_profile_path = nil
      list_of_excluded_warning_paths = [] of String

      parser = OptionParser.new do |opts|
        opts.banner = "Usage: crystal-frontend [options] file.cr\n\nOptions:"
        opts.on("--target TRIPLE", "Target triple to analyze for (default: #{Config.host_target})") { |t| target = t }
        opts.on("--target-profile FILE", "Target profile JSON: target, flags and recorded macro shell output") { |path| profile_path = path }
        opts.on("--record-target-profile FILE", "Write a target profile with the macro shell output this check needed (native builds only)") { |path| record_profile_path = path }
        opts.on("--prelude NAME", "Prelude to use (default: prelude)") { |p| prelude = p }
        opts.on("--error-format FORMAT", "Error output format: text|json (default: text)") { |f| error_format = f }
        opts.on("-D FLAG", "--define FLAG", "Define a compile-time flag for the analyzed program") { |f| defines << f }
        opts.on("--no-color", "Disable colored output") { color = false }
        opts.on("--exclude-warnings PATH", "Exclude warnings from a path (repeatable, replaces the default lib exclusion)") do |path|
          list_of_excluded_warning_paths << path
        end
        opts.on("--memory-limit BYTES", "GC heap cap in bytes (0 disables, maximum #{FrontendMemoryLimit::MAX_BYTES})") { |bytes| memory_limit_text = bytes }
        opts.missing_option do |flag|
          unless flag.in?("--memory-limit", "--exclude-warnings", "--target", "--target-profile")
            raise OptionParser::MissingOption.new(flag)
          end
          STDERR.puts "Error: Missing option: #{flag}"
          exit 1
        end
        opts.on("--collector-off", "No collection until the GC heap reaches #{GCTuning::COLLECTOR_OFF_CEILING_BYTES} bytes, then collect (one check per process)") do
          collector_off_ceiling_text = GCTuning::COLLECTOR_OFF_CEILING_BYTES.to_s
        end
        opts.on("--collector-off-below BYTES", "As --collector-off, with another ceiling (below --memory-limit)") { |bytes| collector_off_ceiling_text = bytes }
        opts.on("--stats", "Print elapsed time of each phase") { stats = true }
        opts.on("--version", "Show version") do
          puts Config.description
          exit
        end
        opts.on("-h", "--help", "Show this message") do
          puts opts
          exit
        end
        opts.unknown_args do |before_dash, _|
          filenames = before_dash
        end
      end
      parser.parse(args)

      if filenames.size != 1
        STDERR.puts parser
        exit 1
      end

      filename = File.expand_path(filenames.first)
      unless File.file?(filename)
        STDERR.puts "Error: file '#{filenames.first}' does not exist"
        exit 1
      end
      begin
        limit_text = memory_limit_text
        bytes = limit_text ? FrontendMemoryLimit.request_bytes(limit_text) : 0_u32
        limit = bytes.to_u64 unless bytes.zero?
        ceiling = if ceiling_text = collector_off_ceiling_text
                    GCTuning.collector_off_ceiling_bytes(ceiling_text, limit)
                  end
      rescue ex : Crystal::Error
        STDERR.puts "Error: #{ex.message}"
        exit 1
      end

      source_code = begin
        File.read(filename)
      rescue IO::Error
        STDERR.puts "Error: cannot read file '#{filenames.first}'"
        exit 1
      end
      profile = if path = profile_path
                  begin
                    FrontendTargetProfile.load(path)
                  rescue JSON::ParseException | InvalidByteSequenceError
                    STDERR.puts "Error: invalid target profile: #{path}"
                    exit 1
                  rescue IO::Error
                    STDERR.puts "Error: cannot read target profile: #{path}"
                    exit 1
                  end
                end
      target ||= profile.try(&.target)

      begin
        analyze(filename, source_code, target, prelude, error_format, color, stats, defines, profile, record_profile_path,
          list_of_excluded_warning_paths, bytes, ceiling)
      rescue ex : Crystal::CodeError
        ex.color = color
        if error_format == "json"
          STDERR.puts ex.to_json
        else
          STDERR.puts ex
        end
        exit 1
      rescue ex : Crystal::Error
        while cause = ex.cause
          STDERR.puts "Error: #{ex.message}"
          break unless cause.is_a?(::Exception)
          ex = cause
        end
        STDERR.puts "Error: #{ex.message}"
        exit 1
      end
    end

    # Validates the source and target before semantic analysis. Explicit
    # warning paths replace the default dependency exclusions.
    def self.analyze(
      filename : String,
      source_code : String,
      target : String?,
      prelude : String,
      error_format : String,
      color : Bool,
      stats : Bool,
      defines : Array(String) = [] of String,
      profile : FrontendTargetProfile? = nil,
      record_profile_path : String? = nil,
      list_of_excluded_warning_paths : Array(String) = [] of String,
      memory_limit_bytes : UInt32 = 0_u32,
      collector_off_ceiling : UInt64? = nil,
    ) : Nil
      progress_tracker = ProgressTracker.new
      progress_tracker.stats = stats

      program = Program.new
      program.filename = filename
      program.codegen_target = FrontendTargetProfile.checked_target(target || Config.host_target.to_s)
      program.color = color
      program.progress_tracker = progress_tracker
      program.user_flags.concat(defines)
      program.flags.concat(defines)
      profile.try &.apply(program)
      FrontendTargetProfile.configure_warnings(program, list_of_excluded_warning_paths)

      node = progress_tracker.stage("Parse") do
        parsed = FrontendAstDepth.parse(source_code, filename, enforces_limits: true) do
          # Validate the entire request before changing the collector. Its
          # fallback must chain to the limit's allocation failure handler.
          FrontendMemoryLimit.apply(memory_limit_bytes.to_u64)
          GCTuning.turn_off_collector_until(collector_off_ceiling) if collector_off_ceiling

          program.define_crystal_constants
          program.recorded_macro_shell_output_by_command = {} of String => String if record_profile_path
          program.requires.add filename
          parser = program.new_parser(source_code)
          parser.filename = filename
          parser.parse
        end

        location = Location.new(program.filename, 1, 1)
        nodes = Expressions.new([Require.new(prelude).at(location), parsed] of ASTNode)
        program.normalize(nodes)
      end

      program.semantic(node)

      program.warnings.report(STDERR)

      if record_profile_path
        recorded = FrontendTargetProfile.new(program.codegen_target.to_s, defines, program.recorded_macro_shell_output_by_command || {} of String => String)
        File.write(record_profile_path, recorded.to_pretty_json)
      end

      if error_format == "json"
        JSON.build(STDOUT) do |json|
          json.object do
            json.field "status", "ok"
            json.field "file", filename
            json.field "target", program.codegen_target.to_s
            json.field "warnings", program.warnings.infos.size
          end
        end
        STDOUT.puts
      else
        puts "frontend: OK (#{filename}, target: #{program.codegen_target})"
      end
    end
  end
end

Crystal::FrontendMain.run
