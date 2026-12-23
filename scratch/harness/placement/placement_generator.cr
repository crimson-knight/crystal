# Writes small Crystal programs that each place one annotation, or one
# look-alike of it, somewhere a program can hold it, and records what the
# compiler must do with each, known by construction.
#
# Usage: placement_generator OUTPUT_DIRECTORY FIRST_SEED COUNT
#
# Program N is built from Random.new(FIRST_SEED + N), so a run is repeatable
# from its seed alone. Writes prog_N.cr, ctrl_N.cr (the same program with
# the placed text removed) and manifest.tsv.
#
# The oracle (SCOPE E1, decision 42). `crystal build` types the code a
# program uses; `crystal docs` stops after the top-level pass, which reads
# no method body, no constant's value and no typeof:
#
# - The built-in annotation Crystal::MethodBounds, spelled any way the parser
#   accepts, by its short name or through an alias, is accepted directly
#   above a def and refused everywhere else ("R") by the pass that reads the
#   code: by both commands where the top-level pass reads it, and by the
#   build alone where only typing does.
# - Text a macro expression or a macro writes counts once it expands.
# - A name that is no annotation is refused with "undefined constant" ("U")
#   where a declaration takes it, and by the build wherever it types the
#   code: #524's rule, which this work leaves alone.
# - Anything else (a user's own Geo::Bounds, a bare Bounds inside module
#   Geo, a comment, a string, a call, a built-in annotation that is not
#   Bounds) is accepted ("A").
#
# One documented limit is recorded with the case: L1 (#555), code nothing
# types (a method nothing calls, a constant nothing reads, a branch that
# never expands) is not read, so `@[Bounds]` there is accepted.
require "./shapes"

module Harness::Placement
  # How the head of the annotation is written. *real* spellings name the
  # built-in annotation; the others name something else.
  record Spelling, label : String, name : String, needs_alias : Bool = false

  LIST_OF_REAL_NAMES = [
    Spelling.new("plain", "Bounds"),
    Spelling.new("global", "::Bounds"),
    Spelling.new("global-space", ":: Bounds"),
    Spelling.new("global-two-spaces", "::  Bounds"),
    Spelling.new("global-tab", "::\tBounds"),
    Spelling.new("global-newline", "::\n    Bounds"),
    Spelling.new("global-comment", ":: # a note\n    Bounds"),
    Spelling.new("global-continued", "::\\\n    Bounds"),
    Spelling.new("global-comment-macro", ":: # see {% if false %}ok{% end %}\n    Bounds"),
    Spelling.new("full", "Crystal::MethodBounds"),
    Spelling.new("full-global", "::Crystal::MethodBounds"),
    Spelling.new("alias", "MyBounds", needs_alias: true),
  ]

  LIST_OF_GEO_NAMES = [
    Spelling.new("geo", "Geo::Bounds"),
    Spelling.new("geo-global", "::Geo::Bounds"),
    Spelling.new("geo-global-space", ":: Geo::Bounds"),
  ]

  LIST_OF_OPENERS = ["", " ", "\t"]
  LIST_OF_GAPS    = ["", " "]
  LIST_OF_CLOSERS = ["", " "]

  # What was placed.
  enum Kind
    Real # the built-in annotation
    GeoQualified
    GeoUnqualified # bare `Bounds` inside module Geo, which declares its own
    Comment
    StringLiteral
    CommentBracketCall     # a comment ending in `@[` above a `Bounds(Int32).new` call
    OtherAnnotationComment # `@[:: # use Bounds(x: 1..2)\n Geo::Note]`
    Word                   # `"Bounds(1)"` without `@[`
    ComputedName           # `@[{{ "Bounds".id }}(x: 1..2)]` in macro text
    ExpressionWritten      # `{{ "@[Bounds(x: 1..2)]\ny = 1".id }}`
    Unknown                # `@[NoSuchAnnotation]`
    OtherBuiltin           # `@[Deprecated]`
  end

  # Where it was placed, and whether the built-in annotation is accepted
  # there (`accepts`) and in a method body (`in_body`).
  # *unread* marks code the top-level pass does not read inside (a method,
  # a fun, a constant's value), where macro text counts as written.
  # *expansion_only* marks a place whose annotation exists only once macro
  # text expands (limit L1).
  record Place, label : String, accepts : Bool, in_body : Bool, macro_text : Bool = false,
    expands : Bool = true, statement : Bool = true, macro_call : Bool = false, unread : Bool = false,
    expansion_only : Bool = false

  LIST_OF_PLACES = [
    Place.new("def", accepts: true, in_body: false, statement: false),
    Place.new("initialize-def", accepts: true, in_body: false, statement: false),
    Place.new("macro-generated-def", accepts: true, in_body: false, statement: false),
    Place.new("body", accepts: false, in_body: true, unread: true),
    Place.new("body-redefined", accepts: false, in_body: true, unread: true),
    Place.new("body-block", accepts: false, in_body: true, unread: true),
    Place.new("body-macro-begin", accepts: false, in_body: true, macro_text: true, unread: true),
    Place.new("body-macro-if-true", accepts: false, in_body: true, macro_text: true, unread: true),
    Place.new("body-macro-if-false", accepts: false, in_body: true, macro_text: true, expands: false, unread: true),
    Place.new("body-macro-for", accepts: false, in_body: true, macro_text: true, unread: true),
    Place.new("body-macro-else", accepts: false, in_body: true, macro_text: true, unread: true),
    Place.new("body-macro-call", accepts: false, in_body: true, macro_call: true, unread: true),
    Place.new("body-macro-text-call", accepts: false, in_body: true, macro_call: true, unread: true, expansion_only: true),
    Place.new("body-macro-call-nested", accepts: false, in_body: true, macro_call: true, unread: true, expansion_only: true),
    Place.new("body-macro-argument-discarded", accepts: true, in_body: true, unread: true),
    Place.new("body-macro-argument-pasted", accepts: false, in_body: true, unread: true, expansion_only: true),
    Place.new("fun-body", accepts: false, in_body: true, unread: true),
    Place.new("parameter", accepts: false, in_body: true, statement: false, unread: true),
    Place.new("constant-value", accepts: false, in_body: false, unread: true),
    Place.new("declared-constant-value", accepts: false, in_body: false, unread: true),
    Place.new("class-constant-value", accepts: false, in_body: false, unread: true),
    Place.new("proc-constant-value", accepts: false, in_body: false, unread: true),
    Place.new("constant-value-macro-begin", accepts: false, in_body: false, macro_text: true, unread: true),
    Place.new("constant-value-macro-if-false", accepts: false, in_body: false, macro_text: true, expands: false, unread: true),
    Place.new("top-level", accepts: false, in_body: false),
    Place.new("top-level-begin", accepts: false, in_body: false),
    Place.new("top-level-if", accepts: false, in_body: false),
    Place.new("top-level-block", accepts: false, in_body: false),
    Place.new("top-level-proc", accepts: false, in_body: false),
    Place.new("top-level-typeof", accepts: false, in_body: false),
    Place.new("top-level-generic-typeof", accepts: false, in_body: false),
    Place.new("top-level-uninitialized-typeof", accepts: false, in_body: false),
    Place.new("top-level-proc-typeof", accepts: false, in_body: false),
    Place.new("class-variable-value", accepts: false, in_body: false),
    Place.new("default-value", accepts: false, in_body: false, unread: true),
    Place.new("top-level-macro-begin", accepts: false, in_body: false, macro_text: true),
    Place.new("top-level-macro-if-false", accepts: false, in_body: false, macro_text: true, expands: false),
    Place.new("class", accepts: false, in_body: false, statement: false),
    Place.new("constant", accepts: false, in_body: false, statement: false),
    Place.new("instance-variable", accepts: false, in_body: false, statement: false),
    Place.new("instance-variable-value", accepts: false, in_body: false),
    Place.new("class-variable", accepts: false, in_body: false, statement: false),
    Place.new("include", accepts: false, in_body: false, statement: false),
    Place.new("alias-declaration", accepts: false, in_body: false, statement: false),
    Place.new("enum-member", accepts: false, in_body: false, statement: false),
    Place.new("enum-member-then-def", accepts: false, in_body: false, statement: false),
    Place.new("fun-def", accepts: false, in_body: false, statement: false),
    Place.new("lib-fun", accepts: false, in_body: false, statement: false),
    Place.new("end-of-file", accepts: false, in_body: false, statement: false),
  ]

  # Where a declaration takes the annotation and looks its name up.
  LIST_OF_LOOKED_UP_PLACES = %w(def initialize-def macro-generated-def parameter class constant instance-variable
    alias-declaration enum-member-then-def fun-def lib-fun)

  # Which namespace holds a body place.
  enum Container
    TopLevel
    Geo
    Shapes
    Instance
  end

  OK_METHOD = <<-CRYSTAL
    @[Bounds(v: 1..2)]
    def ok(v : Int32) : Int32
      raise ArgumentError.new("Invalid v") unless 1 <= v <= 2
      v
    end
    CRYSTAL

  PREAMBLE = <<-CRYSTAL
    module Geo
      annotation Bounds
      end

      annotation Note
      end
    end

    module Shapes
      class Bounds(T)
      end
    end
    CRYSTAL

  # One generated program and its expected outcome.
  class Case
    getter id : Int32
    getter place : Place
    getter kind : Kind
    getter spelling_label : String
    getter container : Container
    getter is_called : Bool
    getter is_crlf : Bool
    getter program : String = ""
    getter control : String = ""

    def initialize(@id : Int32, @place : Place, @kind : Kind, @spelling_label : String, @container : Container,
                   @is_called : Bool, @is_crlf : Bool)
    end

    def write(program : String, control : String) : Nil
      @program = @is_crlf ? program.gsub("\n", "\r\n") : program
      @control = @is_crlf ? control.gsub("\n", "\r\n") : control
    end

    # The documented limit this case falls under, if any.
    def documented_limit : String
      return "none" if @place.accepts || is_looked_up? || is_typed?
      @kind.real? || @kind.computed_name? || @kind.expression_written? ? "L1" : "none"
    end

    # True when the build types the placed code: it reads top-level code,
    # every fun, and the methods and constants the program uses.
    private def is_typed? : Bool
      return false if !@place.expands || @place.label == "body-redefined"
      @is_called || !@place.unread || @place.label == "fun-body"
    end

    # What `crystal build` must do: "A" accept the program, "R" refuse it
    # with the placement error, "U" refuse it with "undefined constant NoSuchAnnotation".
    def expected_build : String
      case @kind
      when .real?, .computed_name?, .expression_written?
        return "A" if @place.accepts
        is_looked_up? || is_typed? ? "R" : "A"
      when .unknown?
        is_looked_up? || is_typed? ? "U" : "A"
      else
        "A"
      end
    end

    private def is_looked_up? : Bool
      @place.label.in?(LIST_OF_LOOKED_UP_PLACES)
    end

    # The tool types the program `crystal build` types, so it refuses what
    # the build refuses.
    def expected_tool : String
      expected_build
    end

    # What `crystal docs` must do. It runs the top-level pass only.
    def expected_docs : String
      # The main pass, which docs does not run, looks these names up.
      return is_looked_up? ? "U" : "A" if @kind.unknown?
      return expected_build if is_looked_up?
      @place.unread || @place.label.includes?("typeof") ? "A" : expected_build
    end

    def manifest_line : String
      [@id, @place.label, @kind.to_s, @spelling_label, @container.to_s, @is_called ? 1 : 0, @is_crlf ? 1 : 0,
       expected_build, expected_tool, documented_limit, @program.bytesize, expected_docs].join('\t')
    end
  end

  class ProgramGenerator
    def initialize(@random : Random, @id : Int32)
    end

    def perform : Case
      kind = pick_kind
      place = pick_place(kind)
      container = pick_container(kind, place)
      spelling = pick_spelling(kind, place)
      is_called = @random.next_bool
      is_crlf = @random.rand(10) == 0
      the_case = Case.new(@id, place, kind, spelling.label, container, is_called, is_crlf)
      item = item_text(kind, spelling, place)
      program = assemble(place, container, item, is_called, spelling.needs_alias)
      control = assemble(place, container, "", is_called, spelling.needs_alias)
      the_case.write(program, control)
      the_case
    end

    private def pick_kind : Kind
      roll = @random.rand(100)
      return Kind::Real if roll < 45
      Kind.values[1 + @random.rand(Kind.values.size - 1)]
    end

    private def pick_place(kind : Kind) : Place
      list_of_places = LIST_OF_PLACES.select do |place|
        # PL35 varies the spelling of Bounds in a parsed argument.
        next kind.real? if place.label.in?("body-macro-argument-discarded", "body-macro-argument-pasted")
        case kind
        when .geo_unqualified?
          (place.label.starts_with?("body") && place.label != "body-redefined") || place.label.in?("class", "constant", "constant-value", "def")
        when .comment_bracket_call?
          place.in_body && !place.macro_call && !place.label.in?("parameter", "fun-body", "body-redefined")
        when .string_literal?, .word?, .comment?
          place.statement || place.label.in?("def", "end-of-file", "class", "constant")
        when .computed_name?
          place.macro_text || place.macro_call
        when .expression_written?
          place.label.in?("body", "body-block", "constant-value", "class-constant-value", "top-level")
        when .geo_qualified?, .other_annotation_comment?, .other_builtin?
          # Crystal itself takes only ThreadLocal above a class variable,
          # and only its own short list above a fun.
          !place.label.in?("class-variable", "fun-def", "lib-fun")
        when .unknown?
          place.label != "class-variable"
        else
          true
        end
      end
      list_of_places.sample(@random)
    end

    private def pick_container(kind : Kind, place : Place) : Container
      return Container::Geo if kind.geo_unqualified?
      return Container::Shapes if kind.comment_bracket_call?
      return Container::TopLevel unless place.label.starts_with?("body")
      # A bare `Bounds` inside module Geo names Geo's own annotation, so
      # every other kind stays outside Geo.
      [Container::TopLevel, Container::TopLevel, Container::Instance].sample(@random)
    end

    private def pick_spelling(kind : Kind, place : Place) : Spelling
      list = if kind.geo_qualified?
               LIST_OF_GEO_NAMES
             elsif kind.real?
               LIST_OF_REAL_NAMES
             else
               LIST_OF_REAL_NAMES.reject(&.needs_alias)
             end
      list.sample(@random)
    end

    # The annotation, written with a random opener, gap, arguments and
    # closer around *name*.
    private def spelled_annotation(name : String, place : Place) : String
      opener = LIST_OF_OPENERS.sample(@random)
      gap = LIST_OF_GAPS.sample(@random)
      closer = LIST_OF_CLOSERS.sample(@random)
      arguments = if place.accepts
                    "#{gap}(v: 1..2)"
                  else
                    @random.next_bool ? "#{gap}(x: 1..2)" : ""
                  end
      "@[#{opener}#{name}#{arguments}#{closer}]"
    end

    private def item_text(kind : Kind, spelling : Spelling, place : Place) : String
      case kind
      when .real?, .geo_qualified?
        spelled_annotation(spelling.name, place)
      when .geo_unqualified?
        spelled_annotation("Bounds", place)
      when .comment?
        "# " + spelled_annotation(spelling.name, place).gsub("\n", "\n# ")
      when .string_literal?
        # Macro control inside a string in macro text would run; keep the
        # string to the annotation's own characters.
        text = spelled_annotation(spelling.name.gsub(/ # see \{% if false %\}ok\{% end %\}/, " # see"), place)
        "s = #{text.inspect}"
      when .comment_bracket_call?
        "# corners, written as @[\nBounds(Int32).new"
      when .other_annotation_comment?
        "@[:: # use Bounds(x: 1..2) on the method\n    Geo::Note]"
      when .computed_name?
        %(@[{{ "Bounds".id }}(x: 1..2)])
      when .expression_written?
        %({{ "@[Bounds(x: 1..2)]\\ny = 1".id }})
      when .unknown?
        "@[NoSuchAnnotation]"
      when .other_builtin?
        "@[Deprecated]"
      else
        %(w = "Bounds(1)")
      end
    end

    # Indents every line of *text* after the first by *indent*.
    private def indented(text : String, indent : String) : String
      text.gsub("\n", "\n#{indent}")
    end

    private def target_statement : String
      "y = 1"
    end

    private def body_item(place : Place, item : String) : String
      return "" if item.empty?
      line = indented(item, "  ")
      line + "\n  " + target_statement
    end

    private def assemble(place : Place, container : Container, item : String, is_called : Bool, needs_alias : Bool) : String
      String.build do |io|
        io << PREAMBLE << "\n\n"
        io << "alias MyBounds = Crystal::MethodBounds\n\n" if needs_alias
        io << OK_METHOD << "\n\n"
        io << place_text(place, container, item, is_called)
        io << "\n"
      end
    end

    private def macro_wrap(place : Place, inner : String, indent : String) : String
      opener, closer = case place.label
                       when .ends_with?("macro-begin")    then {"{% begin %}", "{% end %}"}
                       when .ends_with?("macro-if-true")  then {"{% if true %}", "{% end %}"}
                       when .ends_with?("macro-if-false") then {"{% if false %}", "{% end %}"}
                       when .ends_with?("macro-for")      then {"{% for i in [1] %}", "{% end %}"}
                       else                                    {"{% if false %}\n#{indent}{% else %}", "{% end %}"}
                       end
      "#{opener}\n#{indent}  #{indented(inner, indent + "  ")}\n#{indent}#{closer}"
    end

    private def place_text(place : Place, container : Container, item : String, is_called : Bool) : String
      statement = item.empty? ? "" : "#{item}\n#{target_statement}"
      case place.label
      when "def"
        lines = <<-CRYSTAL
          def #{container.geo? ? "self." : ""}placed(v : Int32) : Int32
            raise ArgumentError.new("Invalid v") unless 1 <= v <= 2
            v
          end
          CRYSTAL
        text = item.empty? ? lines : "#{item}\n#{lines}"
        text = "module Geo\n  #{indented(text, "  ")}\nend" if container.geo?
        call = container.geo? ? "Geo.placed(1)" : "placed(1)"
        is_called ? "#{text}\n\np #{call}" : text
      when "initialize-def"
        lines = "def initialize(@v : Int32)\nend"
        text = item.empty? ? lines : "#{item}\n#{lines}"
        text = "class Crate\n  #{indented(text, "  ")}\nend"
        is_called ? "#{text}\n\nCrate.new(1)" : text
      when "body-redefined"
        text = "def read\n  #{indented(statement, "  ")}\n  1\nend\n\ndef read\n  2\nend"
        is_called ? "#{text}\n\np read" : text
      when "declared-constant-value"
        text = "LIMIT : Int32 = begin\n  #{indented(statement, "  ")}\n  1\nend"
        is_called ? "#{text}\n\np LIMIT" : text
      when "macro-generated-def"
        inner = <<-CRYSTAL
          def generated(v : Int32) : Int32
            raise ArgumentError.new("Invalid v") unless 1 <= v <= 2
            v
          end
          CRYSTAL
        text = item.empty? ? inner : "#{item}\n#{inner}"
        "macro make_bounded\n  #{indented(text, "  ")}\nend\n\nmake_bounded#{is_called ? "\np generated(1)" : ""}"
      when "body", "body-block", "body-macro-begin", "body-macro-if-true", "body-macro-if-false", "body-macro-for", "body-macro-else",
           "body-macro-call", "body-macro-text-call", "body-macro-call-nested",
           "body-macro-argument-discarded", "body-macro-argument-pasted"
        body_place(place, container, item, is_called)
      when "fun-body"
        "fun cb(x : Int32) : Int32\n  #{indented(statement, "  ")}\n  x\nend"
      when "parameter"
        parameter = item.empty? ? "" : "#{indented(item, "    ")} "
        text = "def take(#{parameter}x : Int32) : Int32\n  x\nend"
        is_called ? "#{text}\n\np take(1)" : text
      when "constant-value"
        text = "LIMIT = begin\n  #{indented(statement, "  ")}\n  1\nend"
        text = "module Geo\n  #{indented(text, "  ")}\nend" if container.geo?
        is_called ? "#{text}\n\np #{container.geo? ? "Geo::LIMIT" : "LIMIT"}" : text
      when "class-constant-value"
        text = "class Holder\n  SIZE = begin\n    #{indented(statement, "    ")}\n    1\n  end\nend"
        is_called ? "#{text}\n\np Holder::SIZE" : text
      when "proc-constant-value"
        text = "F = ->(x : Int32) do\n  #{indented(statement, "  ")}\n  x\nend"
        is_called ? "#{text}\n\np F.call(1)" : text
      when "constant-value-macro-begin", "constant-value-macro-if-false"
        inner = statement.empty? ? "" : macro_wrap(place, statement, "  ")
        text = "LIMIT = begin\n  #{inner}\n  1\nend"
        is_called ? "#{text}\n\np LIMIT" : text
      when "top-level"
        statement
      when "top-level-begin"
        "x = begin\n  #{indented(statement, "  ")}\n  1\nend\np x"
      when "top-level-if"
        "if 1 == 1\n  #{indented(statement, "  ")}\nend"
      when "top-level-block"
        "1.times do\n  #{indented(statement, "  ")}\nend"
      when "top-level-proc"
        "f = ->(x : Int32) do\n  #{indented(statement, "  ")}\n  x\nend\np f.call(1)"
      when "top-level-typeof"
        "x = typeof(begin\n  #{indented(statement, "  ")}\n  1\nend)\np x"
      when "top-level-generic-typeof"
        "x = Array(typeof(begin\n  #{indented(statement, "  ")}\n  1\nend)).new\np x"
      when "top-level-uninitialized-typeof"
        "x = uninitialized typeof(begin\n  #{indented(statement, "  ")}\n  1\nend)\nx = 1\np x"
      when "top-level-proc-typeof"
        "f = ->(x : typeof(begin\n  #{indented(statement, "  ")}\n  1\nend)) { x }\np f.call(1)"
      when "class-variable-value"
        text = "class Holder\n  @@count : Int32 = begin\n    #{indented(statement, "    ")}\n    1\n  end\n\n  def self.count\n    @@count\n  end\nend"
        is_called ? "#{text}\n\np Holder.count" : text
      when "default-value"
        text = "def take(x : Int32 = begin\n  #{indented(statement, "  ")}\n  1\nend) : Int32\n  x\nend"
        is_called ? "#{text}\n\np take" : text
      when "top-level-macro-begin", "top-level-macro-if-false"
        statement.empty? ? "" : macro_wrap(place, statement, "")
      when "class"
        text = item.empty? ? "class Marked\nend" : "#{item}\nclass Marked\nend"
        container.geo? ? "module Geo\n  #{indented(text, "  ")}\nend" : text
      when "constant"
        text = item.empty? ? "MARKED = 1" : "#{item}\nMARKED = 1"
        container.geo? ? "module Geo\n  #{indented(text, "  ")}\nend" : text
      when "instance-variable"
        "class Holder\n  #{indented(item, "  ")}\n  @x : Int32 = 1\nend\n\np Holder.new"
      when "instance-variable-value"
        "class Holder\n  @x : Int32 = begin\n    #{indented(statement, "    ")}\n    1\n  end\nend\n\np Holder.new"
      when "class-variable"
        "class Holder\n  #{indented(item, "  ")}\n  @@count = 0\nend"
      when "include"
        "module Mixin\nend\n\nclass Holder\n  #{indented(item, "  ")}\n  include Mixin\nend"
      when "alias-declaration"
        "#{item}\nalias Marked = Int32"
      when "enum-member"
        "enum Color\n  Red\n  #{indented(item, "  ")}\n  Green\nend"
      when "enum-member-then-def"
        # Without the lookup at the member, the annotation would wait for
        # the method below it.
        "enum Color\n  Red\n  #{indented(item, "  ")}\n  Green\n\n  def read(x : Int32) : Int32\n    x\n  end\nend"
      when "fun-def"
        lines = "fun marked_fun(x : Int32) : Int32\n  x\nend"
        item.empty? ? lines : "#{item}\n#{lines}"
      when "lib-fun"
        "lib LibMarked\n  #{indented(item, "  ")}\n  fun marked_read(x : Int32) : Int32\nend"
      else # end-of-file
        "p ok(1)\n#{item}"
      end
    end

    private def body_place(place : Place, container : Container, item : String, is_called : Bool) : String
      inner = body_item(place, item)
      body = case place.label
             when "body"
               inner
             when "body-block"
               inner.empty? ? "" : "1.times do\n    #{indented(inner.lstrip, "  ")}\n  end"
             when "body-macro-call"
               inner.empty? ? "" : "mark_it"
             when "body-macro-text-call"
               inner.empty? ? "" : "{% begin %}\n    mark_it\n  {% end %}"
             when "body-macro-call-nested"
               inner.empty? ? "" : "outer_mark"
             when "body-macro-argument-discarded", "body-macro-argument-pasted"
               argument = inner.empty? ? target_statement : inner
               written = "begin\n    #{indented(argument, "  ")}\n  end"
               # The control draws the same form as its program.
               case @id % 4
               when 0 then "mark_it(#{written})"
               when 1 then "mark_it(x: #{written})"
               when 2 then "Kit.mark_it(#{written})"
               else        "mark_it do\n    #{indented(argument, "  ")}\n  end"
               end
             else
               inner.empty? ? "" : macro_wrap(place, inner.lstrip, "  ")
             end
      macro_definition = if place.label.in?("body-macro-argument-discarded", "body-macro-argument-pasted")
                           case @id % 4
                           when 2 then "module Kit\n  macro mark_it(x)\n    #{place.expansion_only ? "{{ x }}" : "42"}\n  end\nend\n\n"
                           when 3 then "macro mark_it(&block)\n  #{place.expansion_only ? "{{ yield }}" : "42"}\nend\n\n"
                           else        "macro mark_it(x)\n  #{place.expansion_only ? "{{ x }}" : "42"}\nend\n\n"
                           end
                         elsif place.macro_call && !inner.empty?
                           "macro mark_it\n  #{indented(item, "  ")}\n  #{target_statement}\nend\n\n"
                         else
                           ""
                         end
      if place.label == "body-macro-call-nested" && !inner.empty?
        macro_definition += "macro outer_mark\n  mark_it\nend\n\n"
      end
      method = "def #{container.top_level? || container.instance? ? "" : "self."}read\n  #{body}\n  1\nend"
      call = ""
      text = case container
             when .top_level?
               call = "p read"
               method
             when .instance?
               call = "p Shelf.new.read"
               "class Shelf\n  #{indented(method, "  ")}\nend"
             when .geo?
               call = "p Geo.read"
               "module Geo\n  #{indented(method, "  ")}\nend"
             else
               call = "p Shapes.read"
               "module Shapes\n  #{indented(method, "  ")}\nend"
             end
      "#{macro_definition}#{text}#{is_called ? "\n\n#{call}" : ""}"
    end
  end

  def self.run(output_directory : String, first_seed : Int64, count : Int32) : Nil
    Dir.mkdir_p(output_directory)
    File.open(File.join(output_directory, "manifest.tsv"), "w") do |manifest|
      manifest.puts %w(id place kind spelling container called crlf expect_build expect_tool documented bytes expect_docs).join('\t')
      count.times do |index|
        random = Random.new(first_seed + index)
        # Every fourth program comes from the shape families.
        the_case = index % 4 == 3 ? ShapeGenerator.new(random, index).perform : ProgramGenerator.new(random, index).perform
        File.write(File.join(output_directory, "prog_#{index}.cr"), the_case.program)
        File.write(File.join(output_directory, "ctrl_#{index}.cr"), the_case.control)
        manifest.puts the_case.manifest_line
      end
    end
  end
end

usage = "usage: placement_generator OUTPUT_DIRECTORY FIRST_SEED COUNT"
Harness::Placement.run(ARGV[0]? || abort(usage), (ARGV[1]? || abort(usage)).to_i64, (ARGV[2]? || abort(usage)).to_i32)
