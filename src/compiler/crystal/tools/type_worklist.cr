require "json"
require "../semantic/strict_tool_recorder"
require "./type_worklist/*"

module Crystal
  class Command
    private def type_worklist : Nil
      compiler = new_compiler
      compiler.no_codegen = true
      compiler.no_cleanup = true
      format = "text"
      scope = "all"
      top = UInt32::MAX
      parse_with_crystal_opts do |opts|
        opts.banner = "Usage: crystal tool type-worklist FILE [options]"
        opts.on("--format FORMAT", "text (default) or json") do |value|
          abort! "Invalid --format (expected text or json)", :USAGE_ERROR unless value.in?("text", "json")
          format = value
        end
        opts.on("--scope SCOPE", "std, shards, app or all (default)") do |value|
          abort! "Invalid --scope (expected std, shards, app or all)", :USAGE_ERROR unless value.in?(TypeWorklist::SCOPES)
          scope = value
        end
        opts.on("--top N", "Print the first N entries (default all)") do |value|
          limit = value.to_u32? if value.matches?(/\A[0-9]+\z/)
          top = limit || abort!("Invalid --top (expected 0 through 4294967295)", :USAGE_ERROR)
        end
        opts.on("-D FLAG", "--define FLAG", "Define a compile-time flag") do |flag|
          abort! "Expected a nonempty compiler flag", :USAGE_ERROR if flag.empty?
          compiler.flags << flag
        end
        opts.on("--prelude FILE", "Use given file as prelude") { |file| compiler.prelude = file }
        opts.on("--release", "Analyze the release configuration") { compiler.release! }
        opts.on("-h", "--help", "Show this message") do
          STDOUT.puts opts
          exit
        end
      end
      abort! "Expected exactly one FILE", :USAGE_ERROR unless options.size == 1
      recorder = TypeWorklist::Recorder.new
      result = compiler.compile_configure_program(gather_sources(options), "") do |program|
        program.record_worklist(recorder)
      end
      list_of_entries = TypeWorklist.new(result.program, recorder, scope).rank(top)
      if format == "json"
        list_of_entries.to_json(STDOUT)
        STDOUT << '\n'
      else
        list_of_entries.each { |entry| entry.print_to(STDOUT) }
      end
    end
  end

  class Program
    # Enables the existing Call#instantiate records only on the analyzed program.
    # In particular a host compiler invoked by a macro has its own Program.
    def record_worklist(recorder : TypeWorklist::Recorder) : Nil
      @instantiation_records = Hash(UInt64, InstantiationRecord).new
      self.strict_tool_recorder = recorder
    end
  end

  # Ranks observed method specializations and candidate field narrowings.
  class TypeWorklist
    SCOPES = {"std", "shards", "app", "all"}

    # The census stores the exact cache key. The strict tool hook additionally
    # supplies the typed definition, whose result type settles after inference.
    class Recorder < StrictToolRecorder
      getter list_of_targets = {} of UInt64 => Def

      def initialize
        super(Set(String).new)
      end

      # Strict conversion needs a declaration index, ranking only needs calls.
      def record_declaration(a_def : Def, owner : ModuleType, replaced : Def?) : Nil
      end

      # Keeps the typed copy the compiler made, so ranking can read its result type.
      def record_instance(untyped_def : Def, receiver : Type, arg_types : Array(Type),
                          named_arg_types : Array(NamedArgumentType)?, block_arg_type : Type?,
                          typed_def : Def) : Nil
        @list_of_targets[typed_def.object_id] = typed_def
      end
    end

    # The place in the source where a method or field is declared.
    record Site, scope : String, file : String, line : UInt32, column : UInt32, expansion_line : UInt32

    # Missing runtime and backend measurements are distinct from zero savings.
    class Entry
      include JSON::Serializable

      getter kind : String
      getter subject : String
      getter scope : String
      getter file : String
      getter line : UInt32
      getter column : UInt32
      getter expansion_line : UInt32
      getter typed_copies : UInt32
      getter receiver_count : UInt32
      property participating_copies : UInt32 = 0_u32
      property copies_avoided : UInt32 = 0_u32
      @[JSON::Field(key: "signatures")]
      getter list_of_signatures = [] of String
      @[JSON::Field(key: "suggested")]
      getter list_of_suggestions = [] of String
      property current_type : String?
      property instance_bytes : UInt64?
      property narrowed_bytes : UInt64?
      property allocated_bytes : UInt64?
      property narrowed_allocated_bytes : UInt64?
      property bytes_saved : UInt64 = 0_u64
      @[JSON::Field(emit_null: true)]
      property instance_count : UInt64?
      @[JSON::Field(emit_null: true)]
      getter llvm_functions_avoided : UInt32?
      @[JSON::Field(emit_null: true)]
      getter code_bytes_avoided : UInt64?

      def initialize(@kind : String, @subject : String, site : Site, @typed_copies : UInt32 = 0_u32, @receiver_count : UInt32 = 0_u32)
        @scope, @file, @line, @column, @expansion_line = site.scope, site.file, site.line, site.column, site.expansion_line
      end

      # Multiplies the bytes saved per instance by the measured instance count, or by one
      # when no count was measured.
      def estimated_bytes_saved : UInt64
        @bytes_saved * (@instance_count || 1_u64)
      end

      # Writes one line for the entry, then one line for each signature.
      def print_to(io : IO) : Nil
        io << subject << " " << file << ':' << line << ':' << column << " [" << scope << "] "
        if kind == "method"
          io << typed_copies << " copies across " << receiver_count << " receivers, " << copies_avoided << " avoidable"
        else
          io << current_type << ", " << instance_bytes << " -> " << narrowed_bytes << " bytes, "
          io << allocated_bytes << " -> " << narrowed_allocated_bytes << " allocated"
        end
        io << " | suggested " << list_of_suggestions.join(", ") << '\n'
        list_of_signatures.each { |signature| io << "  " << signature << '\n' }
      end
    end

    @std_root : String?
    @list_of_shard_roots : Array(String)
    @list_of_entries = [] of Entry
    @collected = false

    # Expects the recorder that was installed on *program* before its semantic pass, and
    # raises `ArgumentError` for another recorder or for a *scope* outside `SCOPES`.
    def initialize(@program : Program, @recorder : Recorder, @scope : String)
      raise ArgumentError.new("Unknown worklist scope: #{@scope}") unless @scope.in?(SCOPES)
      unless @recorder.same?(@program.strict_tool_recorder)
        raise ArgumentError.new("Expected the recorder installed on this program")
      end
      roots = @program.crystal_path.entries.map { |path| File.expand_path(path).tr("\\", "/") }
      @std_root = roots.find { |path| File.file?(File.join(path, "prelude.cr")) }
      @list_of_shard_roots = roots.reject { |path| path == @std_root || path == Dir.current.tr("\\", "/") }
    end

    # Returns the *top* entries: most avoidable copies first, then most bytes saved, then
    # source position. The first call that asks for any entry collects them all.
    def rank(top : UInt32) : Array(Entry)
      return [] of Entry if top == 0
      return ranked_prefix(top) if @collected
      collect_methods
      collect_fields
      @list_of_entries.sort_by! do |entry|
        {UInt32::MAX - entry.copies_avoided, UInt64::MAX - entry.estimated_bytes_saved,
         entry.file, entry.line, entry.column, entry.expansion_line, entry.subject}
      end
      @collected = true
      ranked_prefix(top)
    end

    private def ranked_prefix(top : UInt32) : Array(Entry)
      # Array indices are Int32. Clip before crossing that API boundary.
      return @list_of_entries.dup if top >= @list_of_entries.size
      @list_of_entries.first(top.to_i32)
    end

    private def site_for(location : Location?) : Site?
      return unless location
      expanded = location.expanded_location
      return unless expanded
      filename = expanded.filename
      return unless filename.is_a?(String)
      path = filename.tr("\\", "/")
      root = @std_root
      if root && (relative = path.lchop?("#{root}/")) && !relative.starts_with?("compiler/")
        scope = "std"
        path = "src/#{relative}"
      else
        relative = Crystal.relative_filename(filename).tr("\\", "/")
        shard = relative.starts_with?("lib/") || relative.includes?("/lib/") ||
                @list_of_shard_roots.any? { |prefix| path.starts_with?("#{prefix}/") }
        scope = shard ? "shards" : "app"
        path = relative
      end
      return unless @scope == "all" || @scope == scope
      Site.new(scope, path, expanded.line_number.to_u32, expanded.column_number.to_u32, location.line_number.to_u32)
    end
  end
end
