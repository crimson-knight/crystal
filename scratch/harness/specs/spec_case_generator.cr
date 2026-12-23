# Writes small Crystal programs that each hold one method carrying
# @[Bounds], over many parameter, return and owner shapes, together with
# the same program with the method's guards removed.
#
# Usage: spec_case_generator OUTPUT_DIRECTORY FIRST_SEED COUNT
#
# Program N comes from Random.new(FIRST_SEED + N). Every name a program
# declares ends in N, so many programs can be required by one spec binary.
# Writes prog_N.cr (the method enforces its bounds), noguard_N.cr (the same
# method without its guard lines), weak_N.cr when the method has a guard
# that can be written too weakly (a float comparison that lets NaN through,
# a one-sided check of a list), ctrl_N.cr (no annotation, to check the
# program itself compiles) and manifest.tsv.
#
# The oracle is the compiler itself: the tool's output must be a refusal
# that writes nothing, or a spec that compiles, passes against prog_N.cr,
# fails against noguard_N.cr and fails against weak_N.cr. The manifest
# records whether the method has a guard a spec can catch (`catchable`), so
# a spec with no failing example against the unguarded method is a miss.
#
# Every random program is labeled from its own parts before the tool runs:
# "write" when each part is one the man page says the tool supports, else
# "refuse-tool:R1||R2" with the reason of each part it does not support (the
# tool stops at one of them). Every second random program is drawn again
# until all its parts are supported, so most of the count checks what the
# tool must write. `any` would be a program nobody judged; none is written.
#
# About one program in five is a fixed shape from the case book with what
# the compiler and the tool must do with it (`expect`, parts separated by
# ";;"):
#   write            the tool must write a spec
#   probe            the spec must hold a wrong-type example
#   refuse-both:T    build and tool must both refuse with text T
#   refuse-tool:T    build accepts, the tool must refuse with text T
#   bad-default      the written spec must fail in one place only, the
#                    example that omits the parameter (the default breaks the bound)
#   openapi-write    --openapi must write too
#   openapi-has:T    the OpenAPI output must name T
#   openapi-lacks:T  the OpenAPI output must leave T out
#
# With HARNESS_NO_DEFAULT_CHECK=1 the compiler under test has no
# compile-time check of defaults (the first three pieces of #442), so the
# shapes with a bad default expect a written spec that fails on it.
require "json"

module Harness::SpecCases
  FIXTURE       = "provide a scalar fixture for "
  IN_FILE       = "private to its file"
  INTEGER_TYPES = %w(Int8 Int16 Int32 Int64 UInt8 UInt16 UInt32 UInt64)
  # Each type's least and greatest value, from the language reference.
  INTEGER_LIMITS = {
    "Int8" => {"-128", "127"}, "Int16" => {"-32768", "32767"},
    "Int32" => {"-2147483648", "2147483647"}, "Int64" => {"-9223372036854775808", "9223372036854775807"},
    "UInt8" => {"0", "255"}, "UInt16" => {"0", "65535"},
    "UInt32" => {"0", "4294967295"}, "UInt64" => {"0", "18446744073709551615"},
  }
  EXACT_FLOATS = [-2.5, -1.0, 0.0, 0.5, 1.0, 1.5, 2.0, 100.0, 1024.0]

  # A parameter of the method. *rule* is nil for an unbounded parameter.
  class Parameter
    getter name : String
    getter type_text : String
    getter rule : String?
    getter list_of_guard_lines : Array(String)
    getter default : String?
    getter shape : String
    getter? catchable : Bool
    # The guard written too weakly, when the rule has a way to do that.
    getter list_of_weak_guard_lines : Array(String)?
    # What `crystal docs` starts the field's text with, and the limits
    # `--openapi` writes for it, both worked out from the drawn rule.
    getter docs_text : String?
    getter openapi_limits : String?
    # Whether the default is outside the rule, and whether only a run shows it.
    getter? bad_default : Bool
    getter? splat_default : Bool

    def initialize(@name : String, @type_text : String, @rule : String?, @list_of_guard_lines : Array(String),
                   @default : String?, @shape : String, @catchable : Bool,
                   @list_of_weak_guard_lines : Array(String)? = nil, @docs_text : String? = nil,
                   @openapi_limits : String? = nil, @bad_default : Bool = false, @splat_default : Bool = false)
    end

    def declaration : String
      default = @default
      text = "#{@name} : #{@type_text}"
      default ? "#{text} = #{default}" : text
    end
  end

  class ProgramBuilder
    getter list_of_declarations = [] of String
    getter list_of_shapes = [] of String
    getter? catchable = false
    getter? uses_free_variable = false
    # Why the tool must refuse the program, one text per unsupported part.
    getter list_of_refusals = [] of String

    def initialize(@random : Random, @id : Int32)
    end

    private def suffix : String
      @id.to_s
    end

    # An exception class the program declares.
    private def exception_class : String
      name = "BadInput#{suffix}"
      declaration = "class #{name} < Exception\nend"
      @list_of_declarations << declaration unless @list_of_declarations.includes?(declaration)
      name
    end

    # The rejection: the raise expression and the rule wrapped around *limit*.
    private def rejection(name : String, limit : String) : {String, String}
      case @random.rand(6)
      when 0
        {"\"Bad #{name} \#{#{name}}\"", "{#{limit}, \"Bad #{name} %{value}\"}"}
      when 1
        {"ArgumentError.new(\"Invalid #{name}\")", "#{limit}"}
      when 2
        klass = exception_class
        {"#{klass}.new(\"Invalid #{name}\")", "{#{limit}, #{klass}}"}
      when 3
        klass = exception_class
        {"#{klass}.new(\"#{name} was \#{#{name}}, 100%\")", "{#{limit}, #{klass}, \"#{name} was %{value}, 100%%\"}"}
      else
        {"ArgumentError.new(\"Invalid #{name}\")", limit}
      end
    end

    # A message given as a bare string is raised as an ArgumentError.
    private def raise_text(expression : String) : String
      expression.starts_with?('"') ? "ArgumentError.new(#{expression})" : expression
    end

    def bounded_parameter(name : String) : Parameter
      nilable = @random.rand(5) == 0
      case @random.rand(100)
      when 0...26  then integer_parameter(name, nilable)
      when 26...38 then float_parameter(name, nilable)
      when 38...48 then string_parameter(name, nilable)
      when 48...60 then array_parameter(name, nilable)
      when 60...72 then list_parameter(name, nilable)
      when 72...78 then bytes_parameter(name, nilable)
      when 78...90 then nilable_marker_parameter(name)
      else              non_nil_marker_parameter(name)
      end
    end

    # *weak_test* is the same test written too weakly: a value the rule
    # refuses passes it. *docs* and *openapi* are the rule as those outputs
    # write it, and *defaults* a value inside it and one outside. The first
    # parameter takes one of the two as its default now and then.
    private def guarded(name : String, type_text : String, nilable : Bool, test : String, limit : String,
                        shape : String, catchable : Bool, weak_test : String? = nil, *, docs : String, openapi : String,
                        defaults : {String, String?}? = nil) : Parameter
      expression, rule = rejection(name, limit)
      # `false` is a value, so a nilable Bool is told from nil by `nil?`.
      prefix = nilable ? "!#{name}.nil? && " : ""
      guard = "raise #{raise_text(expression)} if #{prefix}!(#{test})"
      weak = weak_test.try { |text| ["raise #{raise_text(expression)} if #{prefix}!(#{text})"] }
      @catchable ||= catchable
      @list_of_shapes << shape
      default = nil
      bad = false
      if name == "x" && defaults && @random.rand(3) == 0
        inside, outside = defaults
        bad = !outside.nil? && @random.next_bool
        default = bad ? outside : inside
        @list_of_shapes << (bad ? "default-outside" : "default-inside")
      end
      Parameter.new(name, nilable ? "#{type_text}?" : type_text, rule, [guard], default, shape, catchable, weak,
        "#{docs}#{nilable ? " or nil" : " (non-nil)"}", openapi, bad, bad && default.to_s.includes?('*'))
    end

    private def integer_parameter(name : String, nilable : Bool) : Parameter
      type = INTEGER_TYPES.sample(@random)
      mode = @random.rand(5)
      signed = type.starts_with?("Int")
      small_low = signed ? -@random.rand(5) : @random.rand(3)
      small_high = small_low + 1 + @random.rand(9)
      low_text, high_text = case mode
                            when 0 then {"#{type}::MIN", small_high.to_s}
                            when 1 then {small_low.to_s, "#{type}::MAX"}
                            when 2 then {"#{type}::MIN", "#{type}::MAX"}
                            else        {small_low.to_s, small_high.to_s}
                            end
      exclusive = mode >= 3 && @random.rand(3) == 0
      limit = exclusive ? "#{low_text}...#{(small_high + 1)}" : "#{low_text}..#{high_text}"
      test = "#{low_text} <= #{name} <= #{high_text}"
      # A range that covers its whole type has no value outside it: every
      # value of an unsigned type is at or above 0, its MIN.
      whole_type = mode == 2 || (mode == 1 && !signed && small_low == 0)
      low_value, high_value = {small_low.to_s, small_high.to_s}
      low_docs, high_docs = low_text, exclusive ? (small_high + 1).to_s : high_text
      if low_text.ends_with?("MIN")
        low_value = INTEGER_LIMITS[type][0]
        low_docs = "#{low_text} (#{low_value})"
      end
      if high_text.ends_with?("MAX")
        high_value = INTEGER_LIMITS[type][1]
        high_docs = "#{high_text} (#{high_value})"
      end
      outside = case mode
                when 1 then (small_low - 1).to_s if signed || small_low > 0
                when 2 then nil
                else        (small_high + 1).to_s
                end
      guarded(name, type, nilable, test, limit, "int:#{type}:#{mode}#{exclusive ? ":excl" : ""}", !whole_type,
        docs: "#{low_docs}#{exclusive ? "..." : ".."}#{high_docs}",
        openapi: %("minimum":#{low_value},"maximum":#{high_value}), defaults: {small_low.to_s, outside})
    end

    private def float_parameter(name : String, nilable : Bool) : Parameter
      type = @random.next_bool ? "Float32" : "Float64"
      low, high = EXACT_FLOATS.sample(2, @random).sort
      suffix = type == "Float32" ? "_f32" : ""
      test = "#{low}#{suffix} <= #{name} <= #{high}#{suffix}"
      # NaN is neither below the low end nor above the high end.
      weak_test = "!(#{name} < #{low}#{suffix} || #{name} > #{high}#{suffix})"
      guarded(name, type, nilable, test, "#{low}..#{high}", "float:#{type}", true, weak_test, docs: "#{low}..#{high}",
        openapi: %("minimum":#{low},"maximum":#{high}), defaults: {"#{low}#{suffix}", "#{high + 1}#{suffix}"})
    end

    private def bytes_parameter(name : String, nilable : Bool) : Parameter
      low = @random.rand(3)
      high = low + @random.rand(6)
      guarded(name, "Bytes", nilable, "#{low} <= #{name}.size <= #{high}", "#{low}..#{high}", "bytes-size", true,
        docs: "#{low}..#{high} bytes", openapi: %("minItems":#{low},"maxItems":#{high}))
    end

    private def string_parameter(name : String, nilable : Bool) : Parameter
      low = @random.rand(3)
      high = low + @random.rand(6)
      guarded(name, "String", nilable, "#{low} <= #{name}.size <= #{high}", "#{low}..#{high}", "string-size", true,
        docs: "#{low}..#{high} characters", openapi: %("minLength":#{low},"maxLength":#{high}),
        defaults: {("é" * low).inspect, ("é" * (high + 1)).inspect})
    end

    private def array_parameter(name : String, nilable : Bool) : Parameter
      element = ["Int32", "String", "Bool", "Float64", "Int32?", "String?", "Object", "Value", "Char", "Plain#{suffix}?"].sample(@random)
      declare_plain if element.starts_with?("Plain")
      # Object and Value take nil or anything: no element is the obvious one.
      list_of_refusals << "#{FIXTURE}#{element}" if element.in?("Object", "Value")
      low = @random.rand(2)
      high = low + @random.rand(4)
      guarded(name, "Array(#{element})", nilable, "#{low} <= #{name}.size <= #{high}", "#{low}..#{high}",
        "array-size:#{element.sub(suffix, "N")}", true,
        docs: "#{low}..#{high} items", openapi: %("minItems":#{low},"maxItems":#{high}),
        defaults: element == "Int32" ? {array_of(low), array_of(high + 1)} : nil)
    end

    # An Array(Int32) of *size* items, written out or splatted from a tuple.
    private def array_of(size : Int32) : String
      return "[] of Int32" if size == 0
      items = Array.new(size, "7").join(", ")
      @random.next_bool ? "[#{items}]" : "[*{#{items}}]"
    end

    private def list_parameter(name : String, nilable : Bool) : Parameter
      type, values, outside = [
        {"String", %w("a" "b"), %("zz")},
        {"Int32", %w(1 2 3), "99"},
        {"UInt8", %w(0 255), "7"},
        {"Bool", %w(true), "false"},
        {"Float64", %w(0.5 1.5), "9.5"},
        {"Int8", %w(-128 0 127), "5"},
      ].sample(@random)
      list = "[#{values.join(", ")}]"
      catchable = !(type == "UInt8" && values.size == 256)
      # A check of one side only: every value at or above the first listed.
      weak_test = type.in?("Int32", "Int8", "Float64") ? "#{name} >= #{values.first}" : nil
      guarded(name, type, nilable, "#{list}.includes?(#{name})", list, "list:#{type}", catchable, weak_test,
        docs: "one of #{values.join(", ")}", openapi: %("enum":[#{values.join(",")}#{nilable ? ",null" : ""}]),
        defaults: {values.last, outside})
    end

    private def nilable_marker_parameter(name : String) : Parameter
      type = [
        "Int32?", "String?", "Int32 | String | Nil", "Bool | String | Char | Nil",
        "Bool | String | Char | Symbol | Int32 | Nil", "Bool | String | Char | Symbol | Int8 | Nil",
        "Bool | String | Char | Symbol | Nil",
        "Object", "Value", "Float64 | Int64 | Nil", "Array(Int32)?",
      ].sample(@random)
      @list_of_shapes << "nilable-marker:#{type}"
      Parameter.new(name, type, ":nilable", [] of String, nil, "nilable-marker:#{type}", false)
    end

    private def non_nil_marker_parameter(name : String) : Parameter
      type = ["Int32", "String", "Color#{suffix}", "Plain#{suffix}", "Int32 | String", "Char", "Symbol",
              "Array(Object)", "Array(Value)", "Bytes"].sample(@random)
      declare_enum if type.starts_with?("Color")
      declare_plain if type.starts_with?("Plain")
      case type
      when "Array(Object)", "Array(Value)" then list_of_refusals << "#{FIXTURE}#{type[6...-1]}"
      when "Int32 | String"                then list_of_refusals << "expected a single fixture type"
      when .starts_with?("Color"), .starts_with?("Plain")
        list_of_refusals << "#{FIXTURE}#{type}"
      end
      @list_of_shapes << "non-nil-marker:#{type.sub(suffix, "N")}"
      Parameter.new(name, type, ":non_nil", [] of String, nil, "non-nil-marker:#{type.sub(suffix, "N")}", false)
    end

    private def declare_enum : Nil
      text = "enum Color#{suffix}\n  Red\n  Green\nend"
      @list_of_declarations << text unless @list_of_declarations.includes?(text)
    end

    private def declare_plain : Nil
      text = "class Plain#{suffix}\nend"
      @list_of_declarations << text unless @list_of_declarations.includes?(text)
    end

    # An unbounded parameter of a type the generated spec has to fill in,
    # name or pass by default.
    def unbounded_parameter(name : String) : Parameter
      type, default = [
        {"Int32", "1"}, {"String", %("s")}, {"Bool", "true"}, {"Char", "'c'"}, {"Symbol", ":s"},
        {"Float64", "1.0"}, {"Int32?", "nil"}, {"String?", "nil"}, {"Object", "nil"}, {"Value", "1"},
        {"Reference", nil}, {"Array(Int32)", "[1]"}, {"Array(Object)", nil}, {"Array(Value)", nil},
        {"Hash(String, Int32)", nil}, {"Tuple(Int32, String)", nil}, {"NamedTuple(a: Int32)", nil},
        {"Proc(Int32)", nil}, {"Hidden#{suffix}", nil}, {"Port#{suffix}", "1"}, {"Maybe#{suffix}", "nil"},
        {"Shown#{suffix} | Hidden#{suffix}", nil}, {"Color#{suffix}", "Color#{suffix}::Red"},
        {"Int8", "1"}, {"UInt64", "1"}, {"Plain#{suffix}", nil},
      ].sample(@random)
      declare_type_for(type)
      use_default = default && @random.rand(3) == 0
      if type.includes?("Hidden") || type.starts_with?("Port")
        # Named in the signature, so a default does not help.
        list_of_refusals << IN_FILE
      elsif !use_default && type.starts_with?(/Reference|Array|Hash|Tuple|NamedTuple|Proc|Color|Plain/)
        list_of_refusals << "#{FIXTURE}#{type}"
      end
      shape = "extra:#{type.gsub(suffix, "N")}#{use_default ? "=default" : ""}"
      @list_of_shapes << shape
      Parameter.new(name, type, nil, [] of String, use_default ? default : nil, shape, false)
    end

    # Two parameters of one alias type share its one declaration.
    private def declare_once(declaration : String) : Nil
      @list_of_declarations << declaration unless @list_of_declarations.includes?(declaration)
    end

    private def declare_type_for(type : String) : Nil
      declare_enum if type.includes?("Color")
      declare_plain if type.includes?("Plain")
      if type.includes?("Hidden")
        @list_of_declarations << "class Shown#{suffix}\nend" unless @list_of_declarations.includes?("class Shown#{suffix}\nend")
        text = "private class Hidden#{suffix} < Shown#{suffix}\nend"
        @list_of_declarations << text unless @list_of_declarations.includes?(text)
      end
      declare_once("private alias Port#{suffix} = Int32") if type.starts_with?("Port")
      declare_once("alias Maybe#{suffix} = Int32?") if type.starts_with?("Maybe")
    end

    # The parameter `a : TBoxN` and the bounded `x : TBoxN(Int32)` under
    # `forall TBoxN`, where TBoxN is also the name of a generic class:
    # `TBoxN(Int32)` names that class, so it is concrete.
    def generic_name_parameters : Array(Parameter)
      @uses_free_variable = true
      name = "TBox#{suffix}"
      @list_of_declarations << "class #{name}(A)\nend"
      @list_of_shapes << "forall-shadowing-generic-class"
      list_of_refusals << "#{FIXTURE}#{name}(A)"
      [
        Parameter.new("a", name, nil, [] of String, nil, "forall-variable", false),
        Parameter.new("x", "#{name}(Int32)", ":non_nil", [] of String, nil, "generic-class-named-like-free-variable", false),
      ]
    end
  end

  # One program: owner, method, parameters and returns.
  class ProgramWriter
    getter shapes : String = ""
    getter? catchable : Bool = false
    # What the tool must do with the program, decided from its parts.
    getter expect : String = "any"
    # Per bounded field, what docs and --openapi must say, as JSON.
    getter limits : String = "{}"
    # The fields whose guard has a weak form.
    getter list_of_weak_fields = [] of String
    # The program with every guard that has a weak form written that way.
    getter weak : String?

    def initialize(@random : Random, @id : Int32, @default_check : Bool)
    end

    def perform : {String, String, String}
      builder = ProgramBuilder.new(@random, @id)
      list_of_parameters = [] of Parameter
      if @random.rand(25) == 0
        list_of_parameters.concat(builder.generic_name_parameters)
      else
        list_of_parameters << builder.bounded_parameter("x")
        list_of_parameters << builder.bounded_parameter("w") if @random.rand(4) == 0
        list_of_parameters << builder.unbounded_parameter("y") if @random.rand(2) == 0
        list_of_parameters << builder.unbounded_parameter("z") if @random.rand(6) == 0
      end
      # Defaulted parameters go last.
      list_of_parameters = list_of_parameters.reject(&.default) + list_of_parameters.select(&.default)

      returns_rule, return_type, return_value = pick_return(builder)
      owner_kind = pick_owner
      case owner_kind
      when "instance-required-initialize", "instance-typed-splat" then builder.list_of_refusals << "needs arguments"
      when "instance-private-initialize"                          then builder.list_of_refusals << "is private"
      when "private-class-method"                                 then builder.list_of_refusals << IN_FILE
      end
      method_name = "pick_#{@id}"
      list_of_rules = list_of_parameters.compact_map { |parameter| parameter.rule.try { |rule| "#{parameter.name}: #{rule}" } }
      list_of_rules << "returns: #{returns_rule}" if returns_rule
      free = builder.uses_free_variable? ? " forall TBox#{@id}" : ""
      signature = "#{method_name}(#{list_of_parameters.join(", ", &.declaration)})#{return_type ? " : #{return_type}" : ""}#{free}"
      bounds_line = "@[Bounds(#{list_of_rules.join(", ")})]"
      guards = list_of_parameters.flat_map(&.list_of_guard_lines)

      program = write(builder, owner_kind, bounds_line, signature, guards, return_value)
      unguarded = write(builder, owner_kind, bounds_line, signature, [] of String, return_value)
      control = write(builder, owner_kind, "", signature, guards, return_value)
      if list_of_parameters.any?(&.list_of_weak_guard_lines)
        weak_guards = list_of_parameters.flat_map { |parameter| parameter.list_of_weak_guard_lines || parameter.list_of_guard_lines }
        @weak = write(builder, owner_kind, bounds_line, signature, weak_guards, return_value)
      end
      @catchable = builder.catchable?
      @expect = builder.list_of_refusals.empty? ? "write" : "refuse-tool:#{builder.list_of_refusals.uniq.join("||")}"
      if bad = list_of_parameters.find(&.bad_default?)
        if @default_check && !bad.splat_default?
          @expect = "refuse-both:default #{bad.default} for '#{bad.name}' "
        elsif @expect == "write"
          @expect = "write;;bad-default"
        end
      end
      @list_of_weak_fields = list_of_parameters.select(&.list_of_weak_guard_lines).map(&.name)
      @limits = list_of_parameters.compact_map do |parameter|
        docs, openapi = parameter.docs_text, parameter.openapi_limits
        {parameter.name, {docs: docs, openapi: openapi}} if docs && openapi
      end.to_h.to_json
      bounded = list_of_parameters.count(&.rule)
      builder.list_of_shapes << "second-bounded-parameter" if bounded > 1
      @shapes = (["owner:#{owner_kind}"] + builder.list_of_shapes + (returns_rule ? ["returns:#{return_type.try(&.gsub(@id.to_s, "N"))}"] : [] of String)).join(',')
      {program, unguarded, control}
    end

    private def pick_return(builder : ProgramBuilder) : {String?, String?, String}
      case @random.rand(10)
      when 0, 1, 2 then {"0..5", "Int32", "3"}
      when 3       then {"0..5", "Int32?", "nil"}
      when 4       then {nil, "Int32", "1"}
      when 5
        builder.list_of_declarations << "private class Secret#{@id}\nend"
        builder.list_of_refusals << IN_FILE
        builder.list_of_shapes << "private-return"
        {nil, "Secret#{@id}", "Secret#{@id}.new"}
      when 6
        builder.list_of_declarations << "private class Secret#{@id}\nend"
        builder.list_of_refusals << IN_FILE
        builder.list_of_shapes << "private-return"
        {nil, "Array(Secret#{@id})", "[] of Secret#{@id}"}
      else {nil, nil, "nil"}
      end
    end

    OWNERS = %w(top-level class-method abstract-class-method module-method instance-default instance-defaulted-initialize
      instance-untyped-splat instance-untyped-double-splat instance-required-initialize instance-private-initialize
      instance-typed-splat struct-instance private-class-method generic-class-method)

    private def pick_owner : String
      roll = @random.rand(100)
      return "top-level" if roll < 40
      OWNERS[1 + @random.rand(OWNERS.size - 1)]
    end

    private def write(builder : ProgramBuilder, owner_kind : String, bounds_line : String, signature : String,
                      guards : Array(String), return_value : String) : String
      body = (guards + [return_value]).join("\n  ")
      method = bounds_line.empty? ? "" : "#{bounds_line}\n"
      method += "def #{owner_kind.ends_with?("method") && owner_kind != "top-level" ? "self." : ""}#{signature}\n  #{body}\nend"
      owner = "Owner#{@id}"
      text = case owner_kind
             when "top-level"             then method
             when "class-method"          then "class #{owner}\n  #{indent(method)}\nend"
             when "abstract-class-method" then "abstract class #{owner}\n  #{indent(method)}\nend"
             when "module-method"         then "module #{owner}\n  #{indent(method)}\nend"
             when "private-class-method"  then "private class #{owner}\n  #{indent(method)}\nend"
             when "generic-class-method"  then "class #{owner}(T)\n  #{indent(method)}\nend"
             when "struct-instance"       then "struct #{owner}\n  #{indent(method)}\nend"
             else
               initializer = case owner_kind
                             when "instance-defaulted-initialize" then "def initialize(@seed : Int32 = 1)\nend\n\n"
                             when "instance-untyped-splat"        then "def initialize(*args)\nend\n\n"
                             when "instance-untyped-double-splat" then "def initialize(**opts)\nend\n\n"
                             when "instance-required-initialize"  then "def initialize(@seed : Int32)\nend\n\n"
                             when "instance-private-initialize"   then "private def initialize\nend\n\n"
                             when "instance-typed-splat"          then "def initialize(*args : Int32)\nend\n\n"
                             else                                      ""
                             end
               "class #{owner}\n  #{indent(initializer + method)}\nend"
             end
      (builder.list_of_declarations + [text]).join("\n\n") + "\n"
    end

    private def indent(text : String) : String
      text.gsub("\n", "\n  ").gsub(/\n +\n/, "\n\n")
    end
  end

  # A shape from the case book: its text and what the compiler and the tool
  # must do with it. In *template*, ZZ stands for the program's number, a
  # line ending in "#G" is a guard line and a line ending in "#W" is the
  # same guard written too weakly.
  record FixedShape, label : String, expect : String, catchable : Bool, template : String do
    def program(id : Int32) : String
      lines(id) { |line| line.ends_with?("#W") ? nil : line.rchop("#G").rstrip }
    end

    def unguarded(id : Int32) : String
      lines(id) { |line| line.ends_with?("#W") || line.ends_with?("#G") ? nil : line }
    end

    def control(id : Int32) : String
      program(id).lines.reject(&.lstrip.starts_with?("@[Bounds")).join('\n') + "\n"
    end

    def weak(id : Int32) : String?
      return nil unless template.includes?("#W")
      lines(id) { |line| line.ends_with?("#G") ? nil : line.rchop("#W").rstrip }
    end

    private def lines(id : Int32, & : String -> String?) : String
      template.gsub("ZZ", id.to_s).lines.compact_map { |line| yield line }.join('\n') + "\n"
    end
  end

  CONCRETE = "refuse-both:@[Bounds] needs a concrete type for"
  PRIVATE  = "which is private to its file"
  GUARD_X  = %(  raise ArgumentError.new("Invalid x") unless 1 <= x <= 2 #G)
  HIDDEN   = "class PublicZZ\nend\n\nprivate class HiddenZZ < PublicZZ\nend\n\n"

  # Every case-book shape the generated-spec part holds, with its wanted
  # outcome under the final rules (DECISIONS.md).
  def self.list_of_fixed_shapes : Array(FixedShape)
    list = [] of FixedShape
    add = ->(label : String, expect : String, catchable : Bool, template : String) do
      list << FixedShape.new(label, expect, catchable, template)
      nil
    end

    # Concrete-type check: a bounded type that waits for a call is refused
    # by build and tool alike, called or not.
    {
      "CT01" => "x : typeof(1).class)",
      "CT02" => "x : typeof(1) -> Int32)",
      "CT03" => "x : Int32 -> typeof(1))",
      "CT04" => "x : Proc(typeof(1), Int32))",
      "CT05" => "x : NamedTuple(a: typeof(1)))",
      "CT06" => "x : T.class) forall T",
      "CT07" => "x : T -> Int32) forall T",
      "CT08" => "x : {a: T}) forall T",
      "CT09" => "x : typeof(1) | Nil)",
      "CT10" => "x : Array(typeof(1)))",
      "CT13" => "x : T::Nested) forall T",
      "CT15" => "x : T) forall T",
    }.each do |label, signature|
      add.call(label, CONCRETE, false, "@[Bounds(x: :non_nil)]\ndef pick_ZZ(#{signature}\nend")
    end
    add.call("CT11", CONCRETE, false, "@[Bounds(returns: :non_nil)]\ndef pick_ZZ : Int32 -> typeof(1)\nend")
    {
      "CT13-in-generic"  => "T::Nested",
      "CT14"             => "T.class",
      "CT14-union"       => "T | Nil",
      "CT14-argument"    => "Array(T)",
      "CT14-proc"        => "T -> Int32",
      "CT14-named-tuple" => "{a: T}",
      "CT14-self"        => "self",
      "CT16"             => "T",
    }.each do |label, restriction|
      add.call(label, CONCRETE, false, "class BoxZZ(T)\n  @[Bounds(x: :non_nil)]\n  def pick_ZZ(x : #{restriction}) : Nil\n  end\nend")
    end
    add.call("CT14-returns", CONCRETE, false, "class BoxZZ(T)\n  @[Bounds(returns: :non_nil)]\n  def pick_ZZ : T\n  end\nend")
    # Names that only look like a type variable are concrete.
    add.call("CT12", "build", false, "class TBoxZZ(A)\nend\n\n@[Bounds(x: :non_nil)]\ndef pick_ZZ(a : TBoxZZ, x : TBoxZZ(Int32)) forall TBoxZZ\n  1\nend")
    add.call("CT12-global-path", "build", false, "class TopZZ\nend\n\n@[Bounds(x: :non_nil)]\ndef pick_ZZ(a : TopZZ, x : ::TopZZ) forall TopZZ\n  1\nend")
    add.call("CT14-self-outside-generic", "build", false, "class PlainZZ\n  @[Bounds(x: :non_nil)]\n  def pick_ZZ(x : self) : Nil\n  end\nend")
    add.call("CT14-other-type-in-generic", "refuse-tool:expected a concrete receiver", false, "class OtherZZ\nend\n\nclass BoxZZ(T)\n  @[Bounds(x: :non_nil)]\n  def pick_ZZ(x : OtherZZ) : Nil\n  end\nend")
    # A class method on a generic class.
    add.call("CT17", "write", true, "class BoxZZ(T)\n  @[Bounds(x: 1..2)]\n  def self.pick_ZZ(x : Int32)\n  #{GUARD_X}\n    x\n  end\nend")
    add.call("CT17-parameter", "refuse-tool:expected a signature without type parameters", false, "class BoxZZ(T)\n  @[Bounds(x: 1..2)]\n  def self.pick_ZZ(x : Int32, item : T)\n  #{GUARD_X}\n    x\n  end\nend")
    add.call("CT17-return", "refuse-tool:expected a signature without type parameters", false, "class BoxZZ(T)\n  @[Bounds(x: 1..2)]\n  def self.pick_ZZ(x : Int32) : Array(T)\n  #{GUARD_X}\n    [] of T\n  end\nend")
    add.call("CT17-instance", "refuse-tool:expected a concrete receiver", false, "class BoxZZ(T)\n  @[Bounds(x: 1..2)]\n  def pick_ZZ(x : Int32)\n  #{GUARD_X}\n    x\n  end\nend")

    # Float limits: a literal or a named limit the field's precision cannot
    # hold exactly is refused by name.
    {
      "FL01" => {"1e9223372036854775807", "Float64", "overflows at Float64 precision"},
      "FL02" => {"1.0e-9223372036854775808", "Float64", "underflows to 0.0 at Float64 precision"},
      "FL03" => {"1e2147483647", "Float32", "overflows at Float32 precision"},
      "FL04" => {"1e-2147483650", "Float32", "underflows to 0.0 at Float32 precision"},
      "FL05" => {"10e9223372036854775807", "Float64", "overflows at Float64 precision"},
      "FL06" => {"0.1e-9223372036854775808", "Float32", "underflows to 0.0 at Float32 precision"},
      "FL07" => {"1e9223372036854775808", "Float64", "overflows at Float64 precision"},
      "FL21" => {"0.#{"0" * 49}1", "Float32", "underflows to 0.0 at Float32 precision"},
      "FL22" => {"0.1", "Float64", "rounds at Float64 precision"},
    }.each do |label, (literal, type, message)|
      add.call(label, "refuse-both:#{message}", false, "@[Bounds(x: 0.0..#{literal})]\ndef pick_ZZ(x : #{type})\nend")
    end
    {
      "FL08" => {"BIGZZ = 1e9223372036854775807", "0.0..BIGZZ", "Float64", "which overflows at Float64 precision"},
      "FL09" => {"TINYZZ = 1.0e-9223372036854775808", "0.0..TINYZZ", "Float64", "which underflows to 0.0 at Float64 precision"},
      "FL10" => {"TINYZZ : Float32 = 1e-50", "0.0..TINYZZ", "Float32", "which underflows to 0.0 at Float32 precision"},
      "FL11" => {"TINYZZ : Float32? = 1.0e-50", "0.0..TINYZZ", "Float32", "which underflows to 0.0 at Float32 precision"},
      "FL12" => {"HUGEZZ = 1.0e100_f32", "0.0..HUGEZZ", "Float64", "which overflows at Float32 precision"},
      "FL13" => {"TINYZZ = 1.0e-50_f32", "0.0..TINYZZ", "Float32", "which underflows to 0.0 at Float32 precision"},
      "FL14" => {"TINYZZ = 1.0e-400", "0.0..TINYZZ", "Float64", "which underflows to 0.0 at Float64 precision"},
      "FL15" => {"HUGEZZ = 1.0e400", "0.0..HUGEZZ", "Float64", "which overflows at Float64 precision"},
      "FL16" => {"LIMITZZ = 1.0000000596046448", "0.0..LIMITZZ", "Float32", "rounds at Float32 precision"},
      "FL17" => {"HUGEZZ : Float32 = 1.0e400", "0.0..HUGEZZ", "Float32", "which overflows at Float32 precision"},
      "FL18" => {"NEGZZ : Float32 = -1.0e400", "NEGZZ..0.0", "Float32", "which overflows at Float32 precision"},
      "FL19" => {"TINYZZ : Float32 = 1.0e-400", "0.0..TINYZZ", "Float32", "which underflows to 0.0 at Float32 precision"},
      "FL20" => {"BIGZZ = 1e400\nHALFZZ = BIGZZ / 2", "0.0..HALFZZ", "Float64", "is BIGZZ / 2, and BIGZZ holds 1e400, which overflows at Float64 precision"},
    }.each do |label, (declaration, range, type, message)|
      add.call(label, "refuse-both:#{message}", false, "#{declaration}\n\n@[Bounds(x: #{range})]\ndef pick_ZZ(x : #{type})\nend")
    end
    add.call("FL23", "write", true, "@[Bounds(x: 0e9223372036854775807..1.0)]\ndef pick_ZZ(x : Float64)\n  raise ArgumentError.new(\"Invalid x\") unless 0.0 <= x <= 1.0 #G\n  x\nend")

    # Fixtures.
    add.call("FX01", "write", true, "@[Bounds(x: 1..2)]\ndef pick_ZZ(x : Int32, y : Object, z : Value)\n#{GUARD_X}\n  x\nend")
    add.call("FX02", "refuse-tool:provide a scalar fixture for Object", false, "@[Bounds(x: 0..2)]\ndef pick_ZZ(x : Array(Object)) : Int32\n  raise ArgumentError.new(\"Invalid x\") unless x.size <= 2 #G\n  x.size\nend")
    add.call("FX03", "refuse-tool:provide a scalar fixture for Value", false, "@[Bounds(x: 0..2)]\ndef pick_ZZ(x : Array(Value)) : Int32\n  raise ArgumentError.new(\"Invalid x\") unless x.size <= 2 #G\n  x.size\nend")
    add.call("FX04", "refuse-tool:provide a scalar fixture for Object", false, "@[Bounds(x: :non_nil)]\ndef pick_ZZ(x : Array(Object)) : Int32\n  x.size\nend")
    add.call("FX08", "refuse-tool:can't use Int as generic type argument yet", false, "@[Bounds(x: 0..2)]\ndef pick_ZZ(x : Array(Int)) : Int32\n  raise ArgumentError.new(\"Invalid x\") unless x.size <= 2 #G\n  x.size\nend")
    add.call("FX04-value", "refuse-tool:provide a scalar fixture for Value", false, "@[Bounds(x: :non_nil)]\ndef pick_ZZ(x : Array(Value)) : Int32\n  x.size\nend")
    add.call("FX05", "refuse-tool:provide a scalar fixture for Reference", false, "@[Bounds(x: 1..2)]\ndef pick_ZZ(x : Int32, y : Reference)\n#{GUARD_X}\n  x\nend")
    add.call("FX06", %(write;;openapi-write;;openapi-has:"maxItems";;openapi-lacks:"items"), true, "class ItemZZ\nend\n\n@[Bounds(x: 0..2)]\ndef pick_ZZ(x : Array(ItemZZ?)) : Int32\n  raise ArgumentError.new(\"Invalid x\") unless x.size <= 2 #G\n  x.size\nend")
    # A default is checked against its bound where it is written.
    add.call("FX07", "refuse-both:default 0 for 'x' is outside 1..10", false, "@[Bounds(x: 1..10)]\ndef pick_ZZ(x : Int32 = 0)\n  raise ArgumentError.new(\"Invalid x\") unless 1 <= x <= 10 #G\n  x\nend")
    add.call("FX07-inside", "write", true, "@[Bounds(x: 1..10)]\ndef pick_ZZ(x : Int32 = 10)\n  raise ArgumentError.new(\"Invalid x\") unless 1 <= x <= 10 #G\n  x\nend")
    add.call("FX07-list", %(refuse-both:default "c" for 'x' is not one of), false, "@[Bounds(x: [\"a\", \"b\"])]\ndef pick_ZZ(x : String = \"c\")\n  raise ArgumentError.new(\"Invalid x\") unless [\"a\", \"b\"].includes?(x) #G\n  x\nend")
    add.call("FX07-length", "refuse-both:has 3 characters, outside", false, "@[Bounds(x: 0..2)]\ndef pick_ZZ(x : String = \"abc\")\n  raise ArgumentError.new(\"Invalid x\") unless x.size <= 2 #G\n  x\nend")
    add.call("FX07-length-inside", "write", true, "@[Bounds(x: 0..2)]\ndef pick_ZZ(x : String = \"ab\")\n  raise ArgumentError.new(\"Invalid x\") unless x.size <= 2 #G\n  x\nend")

    # E14 checks the value in the constant's own namespace. Keep the
    # written name in each refusal, including a chain of constants.
    {
      {"FX09-min", %(TITLEZZ = "é"), "write"},
      {"FX09-max", %(TITLEZZ = "éé"), "write"},
      {"FX09-short", %(TITLEZZ = ""), "refuse-both:default TITLEZZ for 'x' has 0 characters, outside 1..2"},
      {"FX09", %(TITLEZZ = "abc"), "refuse-both:default TITLEZZ for 'x' has 3 characters, outside 1..2"},
      {"FX09-chain", %(BASEZZ = "abc"\nTITLEZZ = BASEZZ), "refuse-both:default TITLEZZ for 'x' has 3 characters, outside 1..2"},
    }.each do |label, declaration, expect|
      add.call(label, expect, expect == "write", "#{declaration}\n@[Bounds(x: 1..2)]\ndef pick_ZZ(x : String = TITLEZZ)\n  raise ArgumentError.new(\"Invalid x\") unless 1 <= x.size <= 2 #G\n  x\nend")
    end
    {
      {"FX10-red", %(MODEZZ = "red"), "write"},
      {"FX10-gold", %(MODEZZ = "gold"), "write"},
      {"FX10-chain-inside", %(BASEZZ = "red"\nMODEZZ = BASEZZ), "write"},
      {"FX10", %(MODEZZ = "blue"), %(refuse-both:default MODEZZ for 'x' is not one of ["red", "gold"])},
      {"FX10-chain-outside", %(BASEZZ = "blue"\nMODEZZ = BASEZZ), %(refuse-both:default MODEZZ for 'x' is not one of ["red", "gold"])},
    }.each do |label, declaration, expect|
      add.call(label, expect, expect == "write", "#{declaration}\n@[Bounds(x: [\"red\", \"gold\"])]\ndef pick_ZZ(x : String = MODEZZ)\n  raise ArgumentError.new(\"Invalid x\") unless x == \"red\" || x == \"gold\" #G\n  x\nend")
    end
    {
      {"FX09-integer-min", "1_u8", "write"},
      {"FX09-integer-max", "2_u8", "write"},
      {"FX09-integer-below", "0_u8", "refuse-both:default NZZ for 'x' is outside 1..2"},
      {"FX09-integer-above", "3_u8", "refuse-both:default NZZ for 'x' is outside 1..2"},
    }.each do |label, literal, expect|
      add.call(label, expect, expect == "write", "NZZ = #{literal}\n@[Bounds(x: 1..2)]\ndef pick_ZZ(x : UInt8 = NZZ)\n#{GUARD_X}\n  x\nend")
    end
    add.call("FX10-float-inside", "write", true, "NZZ = 0.5_f32\n@[Bounds(x: [0.5, 1.0])]\ndef pick_ZZ(x : Float32 = NZZ)\n  raise ArgumentError.new(\"Invalid x\") unless x == 0.5 || x == 1.0 #G\n  x\nend")
    add.call("FX10-float-outside", "refuse-both:default NZZ for 'x' is not one of [0.5, 1.0]", false, "NZZ = 1.5_f32\n@[Bounds(x: [0.5, 1.0])]\ndef pick_ZZ(x : Float32 = NZZ)\n  raise ArgumentError.new(\"Invalid x\") unless x == 0.5 || x == 1.0 #G\n  x\nend")
    add.call("FX10-bool-inside", "write", true, "FLAGZZ = false\n@[Bounds(x: [false])]\ndef pick_ZZ(x : Bool = FLAGZZ)\n  raise ArgumentError.new(\"Invalid x\") if x #G\n  x\nend")
    add.call("FX10-bool-outside", "refuse-both:default FLAGZZ for 'x' is not one of [true]", false, "FLAGZZ = false\n@[Bounds(x: [true])]\ndef pick_ZZ(x : Bool = FLAGZZ)\n  raise ArgumentError.new(\"Invalid x\") unless x #G\n  x\nend")

    # A splat holds as many items as its value does when the program runs,
    # so the written spec is what checks such a default.
    {
      {"FX11", "PAIRZZ = [4, 5]\nITEMSZZ = [*PAIRZZ]", "ITEMSZZ", 2, "write"},
      {"FX11-direct", "PAIRZZ = [4, 5]", "[*PAIRZZ]", 2, "write"},
      {"FX11-mixed", "ONEZZ = [5]\nITEMSZZ = [4, *ONEZZ]", "ITEMSZZ", 2, "write"},
      {"FX11-outside", "PAIRZZ = [4, 5]\nITEMSZZ = [*PAIRZZ]", "ITEMSZZ", 1, "write;;bad-default"},
    }.each do |label, declaration, default, size, expect|
      add.call(label, expect, true, "#{declaration}\n@[Bounds(x: #{size}..#{size})]\ndef pick_ZZ(x : Array(Int32) = #{default})\n  raise ArgumentError.new(\"Invalid x\") unless x.size == #{size} #G\n  x\nend")
    end

    # Char and Symbol take markers. E5 and E9 refuse their ranges and
    # lists before the default is considered.
    { {"Char", "'r'"}, {"Symbol", ":red"} }.each do |type, literal|
      method = "def pick_ZZ(x : #{type} = VALUEZZ)\n  x\nend"
      add.call("FX10-#{type}-marker", "write", false, "VALUEZZ = #{literal}\n@[Bounds(x: :non_nil)]\n#{method}")
      add.call("FX10-#{type}-list", "refuse-both:allowed-value lists take String, Bool, integer or float values; 'x' is #{type}", false, "VALUEZZ = #{literal}\n@[Bounds(x: [#{literal}])]\n#{method}")
      add.call("FX09-#{type}-range", "refuse-both:a range applies to numbers, String characters, Array items or Bytes; 'x' is #{type}", false, "VALUEZZ = #{literal}\n@[Bounds(x: 1..2)]\n#{method}")
    end

    # Wrong-type probes: the compiler says which value the parameter refuses.
    {
      "WT01"           => {"Bool | String | Char | Nil", "probe"},
      "WT02"           => {"Bool | String | Char | Symbol | Int32 | Nil", "probe"},
      "WT02-every-int" => {"Bool | String | Char | Symbol | Int8 | Int16 | Int32 | Int64 | Int128 | UInt8 | UInt16 | UInt32 | UInt64 | UInt128 | Nil", "probe"},
      "WT03"           => {"Bool | String | Char | Symbol | Nil", "probe"},
      "WT04"           => {"Object", "no-probe"},
    }.each do |label, (type, probe)|
      add.call(label, "write;;#{probe}", false, "@[Bounds(x: :nilable)]\ndef pick_ZZ(x : #{type})\n  x\nend")
    end
    add.call("WT05", "write;;probe", false, "enum ColorZZ\n  Wrong\nend\n\n@[Bounds(x: :nilable)]\ndef pick_ZZ(x : Bool | String | Char | ColorZZ | Nil)\n  x\nend")

    # Visibility: a spec file cannot name what is private to another file.
    add.call("VIS01", "refuse-tool:names HiddenZZ, #{PRIVATE}", false, "#{HIDDEN}@[Bounds(x: 1..2)]\ndef pick_ZZ(x : Int32, y : PublicZZ | HiddenZZ = PublicZZ.new)\n#{GUARD_X}\n  x\nend")
    add.call("VIS02", "refuse-tool:names HiddenZZ, #{PRIVATE}", false, "#{HIDDEN}@[Bounds(returns: :non_nil)]\ndef pick_ZZ : PublicZZ | HiddenZZ\n  PublicZZ.new\nend")
    add.call("VIS03", "refuse-tool:is private to its file", false, "private alias PortZZ = Int32\n\n@[Bounds(p: 1..2)]\ndef pick_ZZ(p : PortZZ)\n  raise ArgumentError.new(\"Invalid p\") unless 1 <= p <= 2 #G\n  p\nend")
    add.call("VIS04", "refuse-tool:is private to its file", false, "private alias MaybeZZ = Int32?\n\n@[Bounds(p: :nilable)]\ndef pick_ZZ(p : MaybeZZ)\n  p\nend")
    add.call("VIS05", "refuse-tool:names HiddenZZ, #{PRIVATE}", false, "#{HIDDEN}alias ResultZZ = PublicZZ | HiddenZZ\n\n@[Bounds(x: 1..2)]\ndef pick_ZZ(x : Int32) : ResultZZ\n#{GUARD_X}\n  PublicZZ.new\nend")
    add.call("VIS05-alias-of-alias", "refuse-tool:names HiddenZZ, #{PRIVATE}", false, "#{HIDDEN}alias InnerZZ = PublicZZ | HiddenZZ\nalias ResultZZ = Array(InnerZZ)\n\n@[Bounds(x: 1..2)]\ndef pick_ZZ(x : Int32) : ResultZZ\n#{GUARD_X}\n  [] of InnerZZ\nend")
    add.call("VIS05-public", "write", true, "class PublicZZ\nend\n\nclass OtherZZ < PublicZZ\nend\n\nalias ResultZZ = PublicZZ | OtherZZ\n\n@[Bounds(x: 1..2)]\ndef pick_ZZ(x : Int32) : ResultZZ\n#{GUARD_X}\n  PublicZZ.new\nend")
    add.call("VIS06", "refuse-tool:names SecretZZ, #{PRIVATE}", false, "private class SecretZZ\nend\n\n@[Bounds(returns: :non_nil)]\ndef pick_ZZ : Array(SecretZZ)\n  [] of SecretZZ\nend")
    add.call("VIS07", "refuse-tool:names SecretZZ, #{PRIVATE}", false, "private class SecretZZ\nend\n\n@[Bounds(returns: :non_nil)]\ndef pick_ZZ : Hash(String, SecretZZ)\n  {} of String => SecretZZ\nend")
    {
      "VIS08"               => {"def initialize(*args : Int32)", "refuse-tool:needs arguments", false},
      "VIS08-double-splat"  => {"def initialize(**opts : Int32)", "refuse-tool:needs arguments", false},
      "VIS08-untyped-splat" => {"def initialize(*args)", "write", true},
      "VIS09"               => {"def initialize(**opts)", "write", true},
      "VIS10"               => {"protected def initialize", "refuse-tool:is protected", false},
      "VIS10-private"       => {"private def initialize", "refuse-tool:is private", false},
      "VIS10-required"      => {"def initialize(@seed : Int32)", "refuse-tool:needs arguments", false},
      "VIS10-defaulted"     => {"def initialize(@seed : Int32 = 1)", "write", true},
    }.each do |label, (initializer, expect, catchable)|
      add.call(label, expect, catchable, "class MakerZZ\n  #{initializer}\n  end\n\n  @[Bounds(x: 1..2)]\n  def pick_ZZ(x : Int32)\n  #{GUARD_X}\n    x\n  end\nend")
    end
    add.call("VIS11", "refuse-tool:expected a public concrete method;;openapi-write;;openapi-has:pick_ZZ;;openapi-lacks:hidden_ZZ", false,
      "class CrateZZ\n  @[Bounds(x: 1..2)]\n  def pick_ZZ(x : Int32)\n  #{GUARD_X}\n    x\n  end\n\n  @[Bounds(x: 1..2)]\n  private def hidden_ZZ(x : Int32)\n  #{GUARD_X}\n    x\n  end\nend")
    # A private type no written name spells out is found in the resolved type.
    add.call("H03", "refuse-tool:names ZedZZ, #{PRIVATE}", false, "class AlphaZZ\nend\n\nprivate class ZedZZ\nend\n\ndef made_ZZ\n  flag = uninitialized Bool\n  flag ? AlphaZZ.new : ZedZZ.new\nend\n\n@[Bounds(x: 1..2)]\ndef pick_ZZ(x : Int32, y : typeof(made_ZZ) = made_ZZ)\n#{GUARD_X}\n  x\nend")
    add.call("H03-generic-argument", "refuse-tool:names ZedZZ, #{PRIVATE}", false, "private class ZedZZ\nend\n\ndef made_ZZ : Array(ZedZZ)\n  [] of ZedZZ\nend\n\n@[Bounds(x: 1..2)]\ndef pick_ZZ(x : Int32, y : typeof(made_ZZ) = made_ZZ)\n#{GUARD_X}\n  x\nend")
    # With public types the walk finds nothing private. The compiler takes a
    # typeof restriction in a declaration and refuses it in every call, so
    # the tool's check of the written calls refuses with that reason.
    add.call("H03-public", "refuse-tool:can't use typeof in type restrictions", false, "class AlphaZZ\nend\n\nclass ZedZZ\nend\n\ndef made_ZZ\n  flag = uninitialized Bool\n  flag ? AlphaZZ.new : ZedZZ.new\nend\n\n@[Bounds(x: 1..2)]\ndef pick_ZZ(x : Int32, y : typeof(made_ZZ) = made_ZZ)\n#{GUARD_X}\n  x\nend")

    # A bounded initialize is called as Type.new.
    {
      "OTH01"           => {"def initialize(size : Int32)", "write;;openapi-write;;openapi-has:CrateZZ.new", true},
      "OTH01-ivar"      => {"def initialize(@size : Int32)", "write", true},
      "OTH01-protected" => {"protected def initialize(size : Int32)", "refuse-tool:expected a public concrete method;;openapi-write;;openapi-lacks:CrateZZ.new", false},
      "OTH01-private"   => {"private def initialize(size : Int32)", "refuse-tool:expected a public concrete method;;openapi-write;;openapi-lacks:CrateZZ.new", false},
    }.each do |label, (signature, expect, catchable)|
      guard = signature.includes?("@size") ? "@size" : "size"
      add.call(label, expect, catchable, "class CrateZZ\n  @[Bounds(size: 1..2)]\n  #{signature}\n    raise ArgumentError.new(\"Invalid size\") unless 1 <= #{guard} <= 2 #G\n  end\nend")
    end
    # Keyword-only parameters.
    add.call("OTH02", "write", true, "@[Bounds(port: 1..2)]\ndef pick_ZZ(*, port : Int32)\n  raise ArgumentError.new(\"Invalid port\") unless 1 <= port <= 2 #G\n  port\nend")
    add.call("OTH02-around-the-splat", "write", true, "@[Bounds(port: 1..2)]\ndef pick_ZZ(host : String, *, port : Int32, mode : Bool)\n  raise ArgumentError.new(\"Invalid port\") unless 1 <= port <= 2 #G\n  port\nend")
    add.call("OTH02-named-splat", "refuse-tool:expected a public concrete method with ordinary parameters", false, "@[Bounds(port: 1..2)]\ndef pick_ZZ(*hosts : String, port : Int32)\n  raise ArgumentError.new(\"Invalid port\") unless 1 <= port <= 2 #G\n  port\nend")
    # Guards written too weakly: the spec must fail against them.
    {"Float64" => "", "Float32" => "_f32"}.each do |type, suffix|
      add.call("OTH04-#{type}", "write", true, "@[Bounds(x: 0.0..1.0)]\ndef pick_ZZ(x : #{type})\n  raise ArgumentError.new(\"Invalid x\") unless 0.0#{suffix} <= x <= 1.0#{suffix} #G\n  raise ArgumentError.new(\"Invalid x\") if x < 0.0#{suffix} || x > 1.0#{suffix} #W\n  x\nend")
    end
    # OTH03: the source's top-level code ends the process; the examples are
    # listed before the source is required, so they still run and report.
    add.call("OTH03", "write;;alone", true, "@[Bounds(x: 1..2)]\ndef pick_ZZ(x : Int32)\n#{GUARD_X}\n  x\nend\n\nexit")
    add.call("OTH05", "write", true, "@[Bounds(x: [1, 3])]\ndef pick_ZZ(x : Int32)\n  raise ArgumentError.new(\"Invalid x\") unless [1, 3].includes?(x) #G\n  raise ArgumentError.new(\"Invalid x\") if x < 1 || x > 3 #W\n  x\nend")
    add.call("OTH05-one-sided", "write", true, "@[Bounds(x: [1, 2, 3])]\ndef pick_ZZ(x : Int32)\n  raise ArgumentError.new(\"Invalid x\") unless [1, 2, 3].includes?(x) #G\n  raise ArgumentError.new(\"Invalid x\") if x < 1 #W\n  x\nend")
    # Bytes lengths.
    add.call("OTH06", %(write;;openapi-write;;openapi-has:"maxItems"), true, "@[Bounds(b: 1..16)]\ndef pick_ZZ(b : Bytes)\n  raise ArgumentError.new(\"Invalid b\") unless 1 <= b.size <= 16 #G\n  b.size\nend")
    add.call("OTH06-unbounded", "write", true, "@[Bounds(x: 1..2)]\ndef pick_ZZ(x : Int32, b : Bytes)\n#{GUARD_X}\n  x\nend")
    add.call("OTH06-other-slice", "refuse-both:a range applies to numbers, String characters, Array items or Bytes", false, "@[Bounds(b: 1..16)]\ndef pick_ZZ(b : Slice(Int8))\n  b.size\nend")
    # Negated constants as limits.
    add.call("OTH07", "write", true, "LIMITZZ = 5\n\n@[Bounds(x: -LIMITZZ..LIMITZZ)]\ndef pick_ZZ(x : Int32)\n  raise ArgumentError.new(\"Invalid x\") unless -5 <= x <= 5 #G\n  x\nend")
    add.call("OTH07-list", "write", true, "LIMITZZ = 5\n\n@[Bounds(x: [-LIMITZZ, LIMITZZ])]\ndef pick_ZZ(x : Int32)\n  raise ArgumentError.new(\"Invalid x\") unless [-5, 5].includes?(x) #G\n  x\nend")
    add.call("OTH07-float", "write", true, "HALFZZ = 0.5\n\n@[Bounds(x: -HALFZZ..HALFZZ)]\ndef pick_ZZ(x : Float64)\n  raise ArgumentError.new(\"Invalid x\") unless -0.5 <= x <= 0.5 #G\n  x\nend")
    add.call("OTH07-unsigned", "refuse-both:is unsigned, and an unsigned number has no negative", false, "LIMITZZ = 5_u8\n\n@[Bounds(x: -LIMITZZ..5)]\ndef pick_ZZ(x : Int32)\n  x\nend")
    list
  end

  # Every fifth program is a case-book shape, taken in turn; the others are
  # drawn from the seed.
  def self.run(output_directory : String, first_seed : Int64, count : Int32) : Nil
    Dir.mkdir_p(output_directory)
    list_of_fixed = list_of_fixed_shapes
    default_check = ENV["HARNESS_NO_DEFAULT_CHECK"]? != "1"
    File.open(File.join(output_directory, "manifest.tsv"), "w") do |manifest|
      manifest.puts %w(id catchable bytes weak expect shapes limits).join('\t')
      count.times do |index|
        limits = "{}"
        list_of_weak_fields = [] of String
        if index % 5 == 4
          shape = list_of_fixed[(index // 5) % list_of_fixed.size]
          program, unguarded, control, weak = shape.program(index), shape.unguarded(index), shape.control(index), shape.weak(index)
          catchable, expect, shapes = shape.catchable, shape.expect.gsub("ZZ", index.to_s), "case:#{shape.label}"
          if !default_check && expect.matches?(/\Arefuse-both:(default |has \d+ characters)/)
            catchable, expect = true, "write;;bad-default"
          end
        else
          random = Random.new(first_seed + index)
          writer = ProgramWriter.new(random, index, default_check)
          program, unguarded, control = writer.perform
          while index.even? && !writer.expect.starts_with?("write")
            writer = ProgramWriter.new(random, index, default_check)
            program, unguarded, control = writer.perform
          end
          weak, catchable, expect, shapes = writer.weak, writer.catchable?, writer.expect, writer.shapes
          limits, list_of_weak_fields = writer.limits, writer.list_of_weak_fields
        end
        File.write(File.join(output_directory, "prog_#{index}.cr"), program)
        File.write(File.join(output_directory, "noguard_#{index}.cr"), unguarded)
        File.write(File.join(output_directory, "ctrl_#{index}.cr"), control)
        File.write(File.join(output_directory, "weak_#{index}.cr"), weak) if weak
        manifest.puts [index, catchable ? 1 : 0, program.bytesize, weak ? (list_of_weak_fields.empty? ? "x" : list_of_weak_fields.join(',')) : "0", expect, shapes, limits].join('\t')
      end
    end
  end
end

usage = "usage: spec_case_generator OUTPUT_DIRECTORY FIRST_SEED COUNT"
Harness::SpecCases.run(ARGV[0]? || abort(usage), (ARGV[1]? || abort(usage)).to_i64, (ARGV[2]? || abort(usage)).to_i32)
