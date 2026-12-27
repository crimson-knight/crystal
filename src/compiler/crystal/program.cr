require "llvm"
require "json"
require "./types"
require "crystal/digest/md5"

module Crystal
  # A program contains all types and top-level methods related to one
  # compilation of a program.
  #
  # It also carries around all information needed to compile a bunch
  # of files: the unions, the symbols used, all global variables,
  # all required files, etc. Because of this, a Program is usually passed
  # around in every step of a compilation to record and query this information.
  #
  # In a way, a Program is an alternative implementation to having global variables
  # for all of this data, but modeled this way one can easily test and exercise
  # programs because each one has its own definition of the types created,
  # methods instantiated, etc.
  #
  # Additionally, a Program acts as a regular type (a module) that can have
  # types (the top-level types) and methods (the top-level methods), and which
  # can also include other modules (this happens when you do `include Module`
  # at the top-level).
  class Program < NonGenericModuleType
    include DefInstanceContainer

    # All symbols (:foo, :bar) found in the program
    getter symbols = Set(String).new

    # Hash that prevents recursive splat expansions. For example:
    #
    # ```
    # def foo(*x)
    #   foo(x)
    # end
    #
    # foo(1)
    # ```
    #
    # Here x will be {Int32}, then {{Int32}}, etc.
    #
    # The way we detect this is by remembering the types of the splat,
    # associated to a def's object id (the UInt64), and on an instantiation
    # we compare the new type with the previous ones and check if they all
    # contain each other once the method is invoked a number of times recursively
    # (currently 5 times or more).
    getter splat_expansions : Hash(Def, Array(Type)) = ({} of Def => Array(Type)).compare_by_identity

    # All FileModules indexed by their filename.
    # These store file-private defs, and top-level variables in files other
    # than the main file.
    getter file_modules = {} of String => FileModule

    # Types that have instance vars initializers which need to be visited
    # (transformed) by `CleanupTransformer` once the semantic analysis finishes.
    #
    # TODO: this probably isn't needed and we can just traverse all types at the
    # end, and analyze all instance variables initializers that we found. This
    # should simplify a bit of code.
    getter after_inference_types = Set(Type).new

    # Top-level variables found in a program (only in the main file).
    getter vars = MetaVars.new

    # If `true`, doc comments are attached to types and methods.
    property? wants_doc = false

    # The files of this program's macro expansions. Locations refer to a
    # file by its index in a table that holds it weakly, so the program
    # keeps the files alive for as long as it lives.
    getter virtual_files = [] of VirtualFile

    # Where the text of this program's macro expansions is kept (see
    # `MacroSourceStore`), opened on the first expansion.
    getter(macro_source_store : MacroSourceStore?) { MacroSourceStore.open }

    # If `true`, error messages can be colorized
    property? color = true

    # All required files. The set stores absolute files. This way
    # files loaded by `require` nodes are only processed once.
    getter requires = Set(String).new

    # Checks current input bytes and bounds syntax before normalization.
    # An embedded native frontend can select the same limits as the CLI.
    property? enforce_frontend_input_limits : Bool = {{ flag?(:without_llvm) }}

    # Gives native editor checks fresh macro helpers and located errors.
    # The LLVM-free compiler always runs in frontend mode.
    property? frontend_check : Bool = {{ flag?(:without_llvm) || flag?(:wasm32) }}

    # Pre-parsed ASTs from parallel file parsing (Phase 3).
    # Maps absolute filename to parsed (but not yet normalized) AST.
    # Used by require_file in semantic_visitor.cr to skip re-parsing
    # files that were already parsed during the parallel parse phase.
    property pre_parsed_files : Hash(String, ASTNode)? = nil

    # What this program's build read, for a build server that keeps the
    # typed program for the next build (see `InferReuse::SourceRecord`).
    property infer_reuse_record : InferReuse::SourceRecord? = nil

    # Ancestor directories consulted by a frontend shards version lookup.
    getter list_of_manifest_directories = Set(String).new

    # Count the input operations separately from their recorded answers.
    getter frontend_observations = 0_u64

    # Charge an attempted read even when its answer repeats an earlier one.
    def begin_frontend_observation : Nil
      @frontend_observations += 1_u64 if frontend_check? && @infer_reuse_record
    end

    # Collects the typed defs that type inference creates while a build
    # server types an edit again (see `InferReuse::Retyper`).
    property infer_reuse_new_typed_defs : Array(Def)? = nil

    # How many instances of generic types (including tuples and procs) this
    # program made, so that a build server can tell whether re-typing an edit
    # needed a new one.
    property generic_instance_count = 0

    # Whether a `@[ThreadLocal]` in a method made a class variable thread local.
    # A build server then types every edit from scratch (see
    # `InferReuse::Retyper`).
    property? method_sets_thread_local = false

    # All created unions in a program, indexed by an array of opaque
    # ids of each type in the union. The array (the key) is sorted
    # by this opaque id.
    #
    # A program caches them this way so a union of `String | Int32`
    # or `Int32 | String` is represented by a single, unique type
    # in the program.
    getter unions = {} of Array(UInt64) => UnionType

    # A String pool to avoid creating the same strings over and over.
    # This pool is passed to the parser, macro expander, etc.
    property string_pool = StringPool.new

    # File-level dependency graph for incremental compilation.
    # Maps user_file => Set(provider_files): which files each file depends on
    # for type definitions and method calls. Populated during semantic analysis
    # when Call#instantiate resolves method calls across file boundaries.
    getter file_dependencies = Hash(String, Set(String)).new { |h, k| h[k] = Set(String).new }

    record ConstSliceInfo, name : String, element_type : NumberKind, args : Array(ASTNode) do
      def to_bytes : Bytes
        element_size = element_type.bytesize // 8
        bytesize = args.size * element_size
        buffer = Pointer(UInt8).malloc(bytesize)
        ptr = buffer

        args.each do |arg|
          num = arg.as(NumberLiteral)
          case element_type
          in .i8?   then ptr.as(Int8*).value = num.value.to_i8
          in .i16?  then ptr.as(Int16*).value = num.value.to_i16
          in .i32?  then ptr.as(Int32*).value = num.value.to_i32
          in .i64?  then ptr.as(Int64*).value = num.value.to_i64
          in .i128? then ptr.as(Int128*).value = num.value.to_i128
          in .u8?   then ptr.as(UInt8*).value = num.value.to_u8
          in .u16?  then ptr.as(UInt16*).value = num.value.to_u16
          in .u32?  then ptr.as(UInt32*).value = num.value.to_u32
          in .u64?  then ptr.as(UInt64*).value = num.value.to_u64
          in .u128? then ptr.as(UInt128*).value = num.value.to_u128
          in .f32?  then ptr.as(Float32*).value = num.value.to_f32
          in .f64?  then ptr.as(Float64*).value = num.value.to_f64
          end
          ptr += element_size
        end

        buffer.to_slice(bytesize)
      end
    end

    # All constant slices constructed via the `Slice.literal` compiler built-in,
    # indexed by their buffers' internal names (e.g. `$Slice:0`).
    getter const_slices = {} of String => ConstSliceInfo

    # Here we store constants, in the
    # order that they are used. They will be initialized as soon
    # as the program starts, before the main code.
    getter const_initializers = [] of Const

    # The class var initializers stored to be used by the cleanup transformer
    getter class_var_initializers = [] of ClassVarInitializer

    # Counters for the `__temp_*` temporary variables. Each prefix has its own
    # counter, see `#new_temp_var_name` for details.
    @temp_vars = Hash(String, Int32).new { |hash, prefix| hash[prefix] = 1 }

    # The constant for ARGC_UNSAFE
    getter! argc : Const

    # The constant for ARGV_UNSAFE
    getter! argv : Const

    # Default standard output to use in a program, while compiling.
    property stdout : IO = STDOUT

    # Whether to show error trace
    property? show_error_trace = false

    # The main filename of this program
    property filename : String?

    # A `ProgressTracker` object which tracks compilation progress.
    property progress_tracker = ProgressTracker.new

    getter codegen_target = Config.host_target

    getter predefined_constants = Array(Const).new

    {% if flag?(:without_llvm) %}
      # Frontend-only builds have no Compiler instance (that class needs the
      # LLVM backend); incremental-compilation checks treat this as disabled.
      def compiler : Nil
        nil
      end
    {% else %}
      property compiler : Compiler?
    {% end %}

    # The output of each shell command a macro runs (backticks or `system`),
    # by the exact command text, from a target profile. A command found here
    # is not run. Lets a compiler without subprocesses (WASI) check a program
    # for a target whose std library asks `pkg-config` for library versions.
    property macro_shell_answers_by_command : Hash(String, String)? = nil

    # When set, each macro shell command that succeeds is stored here with its
    # output, to record a target profile (see `FrontendTargetProfile`).
    property recorded_macro_shell_output_by_command : Hash(String, String)? = nil

    # Ordered command expansions already consumed by this invocation.
    # Semantic fallback consumes the matching prefix exactly once.
    getter pending_macro_commands = [] of {String, String}

    {% unless flag?(:without_llvm) %}
      # Read only by codegen (fun.cr); a frontend-only build has no Compiler.
      property optimization_mode = Compiler::OptimizationMode::O0
    {% end %}

    def initialize
      super(self, self, "main")

      VirtualFile.current_program_files = @virtual_files

      # Every crystal program comes with some predefined types that we initialize here,
      # like Object, Value, Reference, etc.
      types = self.types

      types["Object"] = object = @object = NonGenericClassType.new self, self, "Object", nil
      object.can_be_stored = false
      object.abstract = true

      types["Reference"] = reference = @reference = NonGenericClassType.new self, self, "Reference", object
      reference.can_be_stored = false

      types["Value"] = value = @value = NonGenericClassType.new self, self, "Value", object
      abstract_value_type(value)

      types["Number"] = number = @number = NonGenericClassType.new self, self, "Number", value
      abstract_value_type(number)

      types["NoReturn"] = @no_return = NoReturnType.new self, self, "NoReturn"
      types["Void"] = @void = VoidType.new self, self, "Void"
      types["Nil"] = @nil = NilType.new self, self, "Nil", value, 1
      types["Bool"] = @bool = BoolType.new self, self, "Bool", value, 1
      types["Char"] = @char = CharType.new self, self, "Char", value, 4

      types["Int"] = int = @int = NonGenericClassType.new self, self, "Int", number
      abstract_value_type(int)

      types["Int8"] = @int8 = IntegerType.new self, self, "Int8", int, 1, 1, :i8
      types["UInt8"] = @uint8 = IntegerType.new self, self, "UInt8", int, 1, 2, :u8
      types["Int16"] = @int16 = IntegerType.new self, self, "Int16", int, 2, 3, :i16
      types["UInt16"] = @uint16 = IntegerType.new self, self, "UInt16", int, 2, 4, :u16
      types["Int32"] = @int32 = IntegerType.new self, self, "Int32", int, 4, 5, :i32
      types["UInt32"] = @uint32 = IntegerType.new self, self, "UInt32", int, 4, 6, :u32
      types["Int64"] = @int64 = IntegerType.new self, self, "Int64", int, 8, 7, :i64
      types["UInt64"] = @uint64 = IntegerType.new self, self, "UInt64", int, 8, 8, :u64
      types["Int128"] = @int128 = IntegerType.new self, self, "Int128", int, 16, 9, :i128
      types["UInt128"] = @uint128 = IntegerType.new self, self, "UInt128", int, 16, 10, :u128

      types["Float"] = float = @float = NonGenericClassType.new self, self, "Float", number
      abstract_value_type(float)

      types["Float32"] = @float32 = FloatType.new self, self, "Float32", float, 4, 9
      types["Float64"] = @float64 = FloatType.new self, self, "Float64", float, 8, 10

      types["Float32x4"] = @float32x4 = SimdVectorType.new self, self, "Float32x4", value, float32, 4
      types["Int32x4"] = @int32x4 = SimdVectorType.new self, self, "Int32x4", value, int32, 4

      types["Symbol"] = @symbol = SymbolType.new self, self, "Symbol", value, 4
      types["Pointer"] = pointer = @pointer = PointerType.new self, self, "Pointer", value, ["T"]
      pointer.struct = true
      pointer.can_be_stored = false

      types["Tuple"] = tuple = @tuple = TupleType.new self, self, "Tuple", value, ["T"]
      tuple.can_be_stored = false

      types["NamedTuple"] = named_tuple = @named_tuple = NamedTupleType.new self, self, "NamedTuple", value, ["T"]
      named_tuple.can_be_stored = false

      types["StaticArray"] = static_array = @static_array = StaticArrayType.new self, self, "StaticArray", value, ["T", "N"]
      static_array.struct = true
      static_array.declare_instance_var("@buffer", static_array.type_parameter("T"))
      static_array.can_be_stored = false

      types["String"] = string = @string = NonGenericClassType.new self, self, "String", reference
      string.declare_instance_var("@bytesize", int32)
      string.declare_instance_var("@length", int32)
      string.declare_instance_var("@c", uint8)

      types["Class"] = klass = @class = MetaclassType.new(self, object, value, "Class")
      klass.can_be_stored = false

      types["Struct"] = struct_t = @struct_t = NonGenericClassType.new self, self, "Struct", value
      abstract_value_type(struct_t)

      types["Enumerable"] = @enumerable = GenericModuleType.new self, self, "Enumerable", ["T"]
      types["Indexable"] = @indexable = GenericModuleType.new self, self, "Indexable", ["T"]

      types["Array"] = @array = GenericClassType.new self, self, "Array", reference, ["T"]
      types["Hash"] = @hash_type = GenericClassType.new self, self, "Hash", reference, ["K", "V"]
      types["Regex"] = @regex = NonGenericClassType.new self, self, "Regex", reference
      types["Range"] = range = @range = GenericClassType.new self, self, "Range", struct_t, ["B", "E"]
      range.struct = true
      types["Slice"] = slice = @slice = GenericClassType.new self, self, "Slice", struct_t, ["T"]
      slice.struct = true

      types["Exception"] = @exception = NonGenericClassType.new self, self, "Exception", reference

      types["Enum"] = enum_t = @enum = NonGenericClassType.new self, self, "Enum", value
      abstract_value_type(enum_t)

      types["Proc"] = @proc = ProcType.new self, self, "Proc", value, ["T", "R"]
      types["Union"] = @union = GenericUnionType.new self, self, "Union", value, ["T"]
      types["Crystal"] = @crystal = NonGenericModuleType.new self, self, "Crystal"

      types["ARGC_UNSAFE"] = @argc = argc_unsafe = Const.new self, self, "ARGC_UNSAFE", Primitive.new("argc", int32)
      types["ARGV_UNSAFE"] = @argv = argv_unsafe = Const.new self, self, "ARGV_UNSAFE", Primitive.new("argv", pointer_of(pointer_of(uint8)))

      argc_unsafe.no_init_flag = true
      argv_unsafe.no_init_flag = true

      predefined_constants << argc_unsafe
      predefined_constants << argv_unsafe

      # Make sure to initialize `ARGC_UNSAFE` and `ARGV_UNSAFE` as soon as the program starts
      const_initializers << argc_unsafe
      const_initializers << argv_unsafe

      types["GC"] = gc = NonGenericModuleType.new self, self, "GC"
      gc.metaclass.as(ModuleType).add_def Def.new("add_finalizer", [Arg.new("object")], Nop.new)

      # Built-in annotations
      types["AlwaysInline"] = @always_inline_annotation = AnnotationType.new self, self, "AlwaysInline"
      types["CallConvention"] = @call_convention_annotation = AnnotationType.new self, self, "CallConvention"
      types["Extern"] = @extern_annotation = AnnotationType.new self, self, "Extern"
      types["Flags"] = @flags_annotation = AnnotationType.new self, self, "Flags"
      types["Link"] = @link_annotation = AnnotationType.new self, self, "Link"
      types["Naked"] = @naked_annotation = AnnotationType.new self, self, "Naked"
      types["NoInline"] = @no_inline_annotation = AnnotationType.new self, self, "NoInline"
      types["Packed"] = @packed_annotation = AnnotationType.new self, self, "Packed"
      types["Primitive"] = @primitive_annotation = AnnotationType.new self, self, "Primitive"
      types["Raises"] = @raises_annotation = AnnotationType.new self, self, "Raises"
      types["ReturnsTwice"] = @returns_twice_annotation = AnnotationType.new self, self, "ReturnsTwice"
      types["ThreadLocal"] = @thread_local_annotation = AnnotationType.new self, self, "ThreadLocal"
      types["Deprecated"] = @deprecated_annotation = AnnotationType.new self, self, "Deprecated"
      types["Experimental"] = @experimental_annotation = AnnotationType.new self, self, "Experimental"
      types["TargetFeature"] = @target_feature_annotation = AnnotationType.new self, self, "TargetFeature"
      types["TypeOnce"] = @type_once_annotation = AnnotationType.new self, self, "TypeOnce"
      types["Override"] = @override_annotation = AnnotationType.new self, self, "Override"
      types["TypeBound"] = @type_bound_annotation = AnnotationType.new self, self, "TypeBound"

      # `@[Bounds]` names this one wherever the program declares no annotation
      # of that name (`SemanticVisitor#lookup_annotation`), so the name
      # `Bounds` stays free for the program's own types, also in code that
      # reopens or includes `Crystal`.
      crystal.types["MethodBounds"] = @bounds_annotation = AnnotationType.new self, crystal, "MethodBounds"

      # definition in `macros/types.cr`
      define_macro_types
    end

    # Returns a new `Parser` for the given *source*, sharing the string pool and
    # warnings with this program.
    def new_parser(source : String, var_scopes = [Set(String).new])
      Parser.new(source, string_pool, var_scopes, warnings)
    end

    # Returns a `LiteralExpander` useful to expand literal like arrays and hashes
    # into simpler forms.
    getter(literal_expander) { LiteralExpander.new self }

    # Returns a `CrystalPath` for this program.
    getter(crystal_path) { CrystalPath.new(codegen_target: codegen_target) }

    # *location* as it reads in a message the compiled program prints: a
    # failed cast, an unreachable type, code that has no type. On wasm32 the
    # file is written relative to the `CRYSTAL_PATH` entry or the working
    # directory it sits in, or by its name alone, so a module carries no
    # absolute path of the machine that built it (wasm32 never decodes a
    # backtrace, so nothing needs the full path). Elsewhere it is the full
    # location, as in a backtrace.
    def location_for_runtime_message(location : Location) : String
      expanded_location = location.expanded_location
      return "" unless expanded_location

      filename = expanded_location.filename
      return expanded_location.to_s unless has_flag?("wasm32") && filename.is_a?(String)

      "#{portable_source_filename(filename)}:#{expanded_location.line_number}:#{expanded_location.column_number}"
    end

    # *filename* relative to the deepest `CRYSTAL_PATH` entry that holds it,
    # else relative to the working directory, else its base name.
    private def portable_source_filename(filename : String) : String
      list_of_source_roots = crystal_path.entries.map { |entry| File.expand_path(entry) }
      list_of_source_roots.sort_by!(&.size).reverse!
      list_of_source_roots.each do |source_root|
        if relative_filename = filename.lchop?(File.join(source_root, ""))
          return relative_filename
        end
      end

      relative_filename = Crystal.relative_filename(filename)
      ::Path[relative_filename].absolute? ? File.basename(filename) : relative_filename
    end

    # Returns a `Var` that has `Nil` as a type.
    # This variable is bound to other nodes in the semantic phase for things
    # that need to be nilable, for example to a variable that's only declared
    # in one branch of an `if` expression.
    getter(nil_var) { Var.new("<nil_var>", nil_type) }

    # Defines a predefined constant in the Crystal module, such as BUILD_DATE and VERSION.
    def define_crystal_constants
      if build_commit = Crystal::Config.build_commit
        build_commit_const = define_crystal_string_constant "BUILD_COMMIT", build_commit
      else
        build_commit_const = define_crystal_nil_constant "BUILD_COMMIT"
      end
      build_commit_const.doc = <<-MD
        The build commit identifier of the Crystal compiler.
        MD

      define_crystal_string_constant "BUILD_DATE", Crystal::Config.date, <<-MD
        The build date of the Crystal compiler.
        MD
      define_crystal_string_constant "CACHE_DIR", CacheDir.instance.dir, <<-MD
        The cache directory configured for the Crystal compiler.

        The value is defined by the environment variable `CRYSTAL_CACHE_DIR` and
        defaults to the user's configured cache directory.
        MD
      define_crystal_string_constant "DEFAULT_PATH", Crystal::Config.path, <<-MD
        The default Crystal path configured in the compiler. This value is baked
        into the compiler and usually points to the accompanying version of the
        standard library.
        MD
      define_crystal_string_constant "DESCRIPTION", Crystal::Config.description, <<-MD
        Full version information of the Crystal compiler. Equivalent to `crystal --version`.
        MD
      define_crystal_string_constant "PATH", Crystal::CrystalPath.default_path, <<-MD
        Colon-separated paths where the compiler searches for required source files.

        The value is defined by the environment variable `CRYSTAL_PATH`
        and defaults to `DEFAULT_PATH`.
        MD
      define_crystal_string_constant "LIBRARY_PATH", Crystal::CrystalLibraryPath.default_path, <<-MD
        Colon-separated paths where the compiler searches for (binary) libraries.

        The value is defined by the environment variables `CRYSTAL_LIBRARY_PATH`.
        MD
      define_crystal_string_constant "VERSION", Crystal::Config.version, <<-MD
        The version of the Crystal compiler.
        MD
      define_crystal_string_constant "LLVM_VERSION", Crystal::Config.llvm_version, <<-MD
        The version of LLVM used by the Crystal compiler.
        MD
      define_crystal_string_constant "HOST_TRIPLE", Crystal::Config.host_target.to_s, <<-MD
        The LLVM target triple of the host system (the machine that the compiler runs on).
        MD
      define_crystal_string_constant "TARGET_TRIPLE", codegen_target.to_s, <<-MD
        The LLVM target triple of the target system (the machine that the compiler builds for).
        MD
      define_string_array_constant "USER_FLAGS", user_flags, <<-MD
        The flags provided by the user via the `-D` command line argument.
        MD
      define_string_array_constant "ALL_FLAGS", flags, <<-MD
        The combined flags of the user and the program, including the target triple and the user flags.
        MD
    end

    private def define_crystal_string_constant(name, value, doc = nil)
      define_crystal_constant name, StringLiteral.new(value).tap(&.set_type(string)), doc
    end

    private def define_constant(name, value, doc = nil) : Const
      crystal.types[name] = const = Const.new self, crystal, name, value
      const.doc = doc
      const
    end

    private def define_string_array_constant(name, ary, doc = nil) : Const
      node = ArrayLiteral.map(ary) { |item| StringLiteral.new(item) }
      if ary.empty?
        node.of = Path.global("String")
      end
      define_constant(name, node, doc: doc)
    end

    private def define_crystal_nil_constant(name, doc = nil)
      define_crystal_constant name, NilLiteral.new.tap(&.set_type(self.nil)), doc
    end

    private def define_crystal_constant(name, value, doc = nil) : Const
      crystal.types[name] = const = Const.new self, crystal, name, value
      const.no_init_flag = true
      const.doc = doc

      predefined_constants << const
      const
    end

    {% unless flag?(:without_llvm) %}
      property(target_machine : LLVM::TargetMachine) { codegen_target.to_target_machine }
    {% end %}

    def codegen_target=(@codegen_target : Codegen::Target) : Codegen::Target
      @codegen_target
    end

    # Returns the `Type` for `Array(type)`
    def array_of(type)
      array.instantiate [type] of TypeVar
    end

    # Returns the `Type` for `Hash(key_type, value_type)`
    def hash_of(key_type, value_type)
      hash_type.instantiate [key_type, value_type] of TypeVar
    end

    # Returns the `Type` for `Range(begin_type, end_type)`
    def range_of(begin_type, end_type)
      range.instantiate [begin_type, end_type] of TypeVar
    end

    # Returns the `Type` for `Tuple(*types)`
    def tuple_of(types)
      type_vars = types.map &.as(TypeVar)
      tuple.instantiate(type_vars)
    end

    # Returns the `Type` for `NamedTuple(**entries)`
    def named_tuple_of(entries : Hash(String, Type) | NamedTuple)
      entries = entries.map { |k, v| NamedArgumentType.new(k.to_s, v.as(Type)) }
      named_tuple_of(entries)
    end

    # :ditto:
    def named_tuple_of(entries : Array(NamedArgumentType))
      named_tuple.instantiate_named_args(entries)
    end

    # Returns the `Type` for `type | Nil`
    def nilable(type)
      case type
      when self.nil, self.no_return
        # Nil | Nil      # => Nil
        # NoReturn | Nil # => Nil
        self.nil
      when UnionType
        types = Array(Type).new(type.union_types.size + 1)
        types.concat type.union_types
        types << self.nil unless types.includes? self.nil
        union_of types
      else
        union_of self.nil, type
      end
    end

    # Returns the `Type` for `type1 | type2`
    def union_of(type1, type2)
      # T | T # => T
      return type1 if type1 == type2

      union_of([type1, type2] of Type).not_nil!
    end

    # Returns the `Type` for `Union(*types)`
    def union_of(types : Array)
      case types.size
      when 0
        nil
      when 1
        types.first
      else
        types.sort_by! &.opaque_id
        opaque_ids = types.map(&.opaque_id)
        unions[opaque_ids] ||= make_union_type(types, opaque_ids)
      end
    end

    # Rebuilds process-local state after loading a type-inference snapshot.
    # Hash default blocks are absent and union keys depend on object IDs.
    def adopt_after_snapshot : Nil
      {% unless flag?(:without_llvm) %}
        # SnapshotWriter encodes every Compiler as external slot 1. The
        # loaded host would therefore be the application compiler itself.
        # Recreate it lazily so a generator build has its own flags, input
        # digests and skip state. Keep the caller's observed inputs intact.
        @host_compiler = nil
        @compiled_macros_cache.clear
      {% end %}

      temp_vars = Hash(String, Int32).new { |hash, prefix| hash[prefix] = 1 }
      temp_vars.merge!(@temp_vars)
      @temp_vars = temp_vars
      file_dependencies = Hash(String, Set(String)).new { |hash, key| hash[key] = Set(String).new }
      file_dependencies.merge!(@file_dependencies)
      @file_dependencies = file_dependencies
      list_of_unions = @unions.values
      @unions.clear
      list_of_unions.each do |union|
        @unions[union.union_types.map(&.opaque_id).sort!] = union
      end
    end

    private def make_union_type(types, opaque_ids)
      # NilType has opaque_id == 0
      has_nil = opaque_ids.first == 0

      if has_nil
        # Check if it's a Nilable type
        if types.size == 2
          other_type = types[1]
          if other_type.reference_like? && !other_type.virtual?
            return NilableType.new(self, other_type)
          else
            untyped_type = other_type.remove_typedef
            if untyped_type.proc?
              return NilableProcType.new(self, other_type)
            end
          end
        end

        # Remove the Nil type now and later insert it at the end
        nil_type = types.shift
      end

      # Sort by name so a same union type, say `Int32 | String`, always is named that
      # way, regardless of the actual order of the types. However, we always put
      # Nil at the end, inside the `nil_type` check.
      types.sort_by! &.to_s

      if nil_type
        types.push nil_type

        if types.all?(&.reference_like?)
          return NilableReferenceUnionType.new(self, types)
        else
          return MixedUnionType.new(self, types)
        end
      end

      if types.all? &.reference_like?
        return ReferenceUnionType.new(self, types)
      end

      MixedUnionType.new(self, types)
    end

    # Returns the `Type` for `Proc(*types)`
    def proc_of(types : Array)
      type_vars = types.map &.as(TypeVar)
      unless type_vars.empty?
        type_vars[-1] = self.nil if type_vars[-1].is_a?(VoidType)
      end
      proc.instantiate(type_vars)
    end

    # Returns the `Type` for `Proc(*nodes.map(&.type), return_type)`
    def proc_of(nodes : Array(ASTNode), return_type : Type)
      type_vars = Array(TypeVar).new(nodes.size + 1)
      nodes.each do |node|
        type_vars << node.type
      end
      return_type = self.nil if return_type.void?
      type_vars << return_type
      proc.instantiate(type_vars)
    end

    # Returns the `Type` for `Pointer(type)`
    def pointer_of(type)
      pointer.instantiate([type] of TypeVar)
    end

    # Returns the `Type` for `StaticArray(type, size)`
    def static_array_of(type, size)
      static_array.instantiate([type, NumberLiteral.new(size)] of TypeVar)
    end

    # A lookup as written, its optional origin and the exact ordered result
    # selected by the resolver during this compilation.
    record RecordedRequire, filename : String, relative_to : String?, list_of_found_filenames : Array(String) do
      include JSON::Serializable
    end
    property recorded_requires = [] of RecordedRequire

    {% unless flag?(:without_llvm) %}
      getter lookup_evidence = LookupEvidence.new
      getter selection_evidence = LookupEvidence.new
    {% end %}

    # Records the original query, its lookup origin and the ordered files
    # selected during semantic analysis. An absent result records no files.
    def record_require(filename : String, relative_to : String?, files : Array(String)?) : Nil
      query = RecordedRequire.new(filename, relative_to, files || [] of String)
      {% unless flag?(:without_llvm) %}
        lookup_evidence.observe(query)
      {% end %}
      recorded_requires << query
    end

    # A glob require (`require "./models/**"`) and the files it found, in
    # order. An incremental build finds them again to tell a new or removed
    # file, which no fingerprint of the files it found can show.
    record GlobRequire, filename : String, relative_to : String, list_of_found_filenames : Array(String) do
      include JSON::Serializable
    end
    getter list_of_glob_requires = [] of GlobRequire

    def record_glob_require(filename : String, relative_to : String?, list_of_found_filenames : Array(String)) : Nil
      return unless relative_to
      return unless filename.ends_with?("/*") || filename.ends_with?("/**")

      glob_require = GlobRequire.new(filename, relative_to, list_of_found_filenames)
      list_of_glob_requires << glob_require unless list_of_glob_requires.includes?(glob_require)
    end

    # A program a macro ran (`run`) and its arguments. An incremental build
    # compiles again when a file such a program can read changed (see
    # `MacroProgramInputs`).
    record MacroProgramRun, filename : String, list_of_arguments : Array(String) do
      include JSON::Serializable
    end
    getter list_of_macro_program_runs = [] of MacroProgramRun
    getter list_of_generator_queries = [] of RecordedRequire

    # Provides the distinct tools for callers that only need membership.
    def set_of_macro_program_runs : Set(MacroProgramRun)
      list_of_macro_program_runs.to_set
    end

    # Returns distinct selection queries. Mutations affect only this copy.
    def set_of_generator_queries : Set(RecordedRequire)
      list_of_generator_queries.to_set
    end

    # Retains repeated selections even when two queries chose the same path.
    def record_generator_selection(query : RecordedRequire) : Nil
      {% unless flag?(:without_llvm) %}
        selection_evidence.observe(query)
      {% end %}
      list_of_generator_queries << query
    end

    def record_macro_program_run(filename : String, list_of_arguments : Array(String)) : Nil
      list_of_macro_program_runs << MacroProgramRun.new(filename, list_of_arguments.dup)
    end

    {% unless flag?(:without_llvm) %}
      # Inputs observed before each macro program runs, when a later
      # incremental build or the build server can reuse the result.
      property macro_program_inputs : MacroProgramInputs? = nil
    {% end %}

    def run_requires(node : Require, filenames, &) : Nil
      dependency_printer = compiler.try(&.dependency_printer)

      filenames.each do |filename|
        unseen_file = requires.add?(filename)

        dependency_printer.try(&.enter_file(filename, unseen_file))

        if unseen_file
          yield filename
        end

        dependency_printer.try(&.leave_file)
      end
    end

    # Finds *filename* in the configured CRYSTAL_PATH for this program,
    # relative to *relative_to*.
    def find_in_path(filename, relative_to = nil) : Array(String)?
      crystal_path.find filename, relative_to
    end

    {% for name in %w(object no_return value number reference void nil bool char int int8 int16 int32 int64 int128
                     uint8 uint16 uint32 uint64 uint128 float float32 float64 float32x4 int32x4 string symbol pointer enumerable indexable
                     array static_array exception tuple named_tuple proc union enum range slice regex crystal
                     packed_annotation thread_local_annotation no_inline_annotation target_feature_annotation
                     always_inline_annotation naked_annotation returns_twice_annotation
                     raises_annotation primitive_annotation call_convention_annotation
                     flags_annotation link_annotation extern_annotation deprecated_annotation experimental_annotation
                     type_once_annotation override_annotation type_bound_annotation bounds_annotation) %}
      def {{name.id}}
        @{{name.id}}.not_nil!
      end
    {% end %}

    # Returns the `Nil` type
    def nil_type
      @nil.not_nil!
    end

    # Returns the `Hash` type
    def hash_type
      @hash_type.not_nil!
    end

    def type_from_literal_kind(kind : NumberKind)
      case kind
      in .i8?   then int8
      in .i16?  then int16
      in .i32?  then int32
      in .i64?  then int64
      in .i128? then int128
      in .u8?   then uint8
      in .u16?  then uint16
      in .u32?  then uint32
      in .u64?  then uint64
      in .u128? then uint128
      in .f32?  then float32
      in .f64?  then float64
      end
    end

    def int_type(signed, size)
      if signed
        case size
        when  1 then int8
        when  2 then int16
        when  4 then int32
        when  8 then int64
        when 16 then int128
        else
          raise "BUG: Invalid int size: #{size}"
        end
      else
        case size
        when  1 then uint8
        when  2 then uint16
        when  4 then uint32
        when  8 then uint64
        when 16 then uint128
        else
          raise "BUG: Invalid int size: #{size}"
        end
      end
    end

    # Returns the `IntegerType` that matches the given Int value
    def int?(int)
      case int
      when Int8    then int8
      when Int16   then int16
      when Int32   then int32
      when Int64   then int64
      when Int128  then int128
      when UInt8   then uint8
      when UInt16  then uint16
      when UInt32  then uint32
      when UInt64  then uint64
      when UInt128 then uint128
      else
        nil
      end
    end

    # Returns the `Struct` type
    def struct
      @struct_t.not_nil!
    end

    # Returns the `Class` type
    def class_type
      @class.not_nil!
    end

    def new_temp_var(node : ASTNode) : Var
      # TODO: is it safe to add `.at(node)` here?
      Var.new(new_temp_var_name(node))
    end

    def new_temp_var(prefix : String? = nil) : Var
      Var.new(new_temp_var_name(prefix))
    end

    # Returns a unique variable name associated with the given AST *node*.
    #
    # Nodes with a location include the first 8 digits of the filename's MD5
    # digest as part of the prefix, e.g. all names originating from `foo.cr` use
    # the prefix `__temp_cd6ae5dd_*`. This localizes the impact on incremental
    # object file generation to all types defined or reopened in that same file.
    def new_temp_var_name(node : ASTNode) : String
      if filename = node.location.try(&.original_filename)
        # the parser creates `Location`s with an empty filename by default,
        # assume they are equivalent to `nil` to make compiler specs less noisy
        unless filename == ""
          prefix = "__temp_#{Crystal::Digest::MD5.hexdigest(filename)[0, 8]}_"
        end
      end

      new_temp_var_name(prefix)
    end

    # Returns a unique variable name associated with the given *prefix*.
    #
    # By convention, the prefix must start with `__temp_`, and defaults to it as
    # well.
    def new_temp_var_name(prefix : String? = nil) : String
      prefix ||= "__temp_"
      id = @temp_vars.update(prefix, &.succ)
      "#{prefix}#{id}"
    end

    # Colorizes the given object, depending on whether this program
    # is configured to use colors.
    def colorize(obj)
      obj.colorize.toggle(@color)
    end

    private def abstract_value_type(type)
      type.abstract = true
      type.struct = true
      type.can_be_stored = false
    end

    # Next come overrides for the type system

    def metaclass
      self
    end

    def type_desc
      "main"
    end

    def add_def(node : Def)
      if file_module = check_private(node)
        file_module.add_def node
      else
        super
      end
    end

    def add_macro(node : Macro)
      if file_module = check_private(node)
        file_module.add_macro node
      else
        super
      end
    end

    def lookup_private_matches(filename, signature, analyze_all = false)
      file_module?(filename).try &.lookup_matches(signature, analyze_all: analyze_all)
    end

    def file_module?(filename)
      file_modules[filename]?
    end

    def file_module(filename)
      file_modules[filename] ||= FileModule.new(self, self, filename)
    end

    def check_private(node)
      return nil unless node.visibility.private?

      filename = node.location.try &.original_filename
      return nil unless filename

      file_module(filename)
    end

    def to_s(io : IO) : Nil
      io << "<Program>"
    end
  end
end
