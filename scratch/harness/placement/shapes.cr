# Three families of programs the first generator never drew, each with an
# answer known from how it is built. The review of #529 found a defect in
# every one of them.
#
# shared-name: a macro writes an annotation, and a method has the macro's
#   name. A call without a receiver reaches the method when the method is on
#   the same side (instance or class) of a type the body runs in: its own
#   type, a parent, an included module, a subclass, a type that includes or
#   extends the module that holds the body, or the object of a `with ...
#   yield` block, however that block gets its object. Then every command
#   accepts the program. Otherwise the call reaches the macro: the build
#   refuses a written `@[Bounds]` where a called method expands it, and docs,
#   which types no body, accept it (decision 42). A computed name that turns
#   into another built-in annotation is accepted everywhere (decision 41).
# body-end: an annotation is the last thing in a type's body. Its name is
#   one the body can see.
# inherited-parameter: a bounded parameter's type names a type parameter of
#   a generic parent or module. It is refused while the owner passes its own
#   type parameter there, at any depth, and accepted for a concrete type.
module Harness::Placement
  # A program whose expected answers are given, not computed.
  class ShapeCase
    getter program : String
    getter control : String

    def initialize(@id : Int32, @family : String, @kind : String, @detail : String, @is_called : Bool,
                   @expected_build : String, @expected_docs : String, @program : String, @control : String)
    end

    def manifest_line : String
      [@id, @family, @kind, @detail, "-", @is_called ? 1 : 0, 0, @expected_build, @expected_build, "none",
       @program.bytesize, @expected_docs].join('\t')
    end
  end

  class ShapeGenerator
    def initialize(@random : Random, @id : Int32)
    end

    def perform : ShapeCase
      case @random.rand(4)
      when 0, 1 then shared_name
      when 2    then body_end
      else           inherited_parameter
      end
    end

    # Where the method is, seen from the type that holds the body.
    RELATIONS = %w(none own parent included includer extender subclass generic-subclass with-object with-super with-previous-def with-macro with-expression)

    private def shared_name : ShapeCase
      relation = RELATIONS.sample(@random)
      writes_bounds = @random.next_bool
      body_side = @random.next_bool ? "" : "self."
      method_side = @random.next_bool ? "" : "self."
      # A module's own class methods are not inherited.
      runs_with = relation.starts_with?("with-")
      body_side = "" if runs_with || relation.in?("includer", "extender", "included")
      method_side = "" if runs_with || relation == "included"
      in_block = @random.next_bool || runs_with
      is_called = @random.next_bool
      is_getter = method_side.empty? && @random.next_bool

      hides = case relation
              when "none"     then false
              when "extender" then method_side == "self."
              else                 method_side == body_side
              end
      method = if is_getter
                 "def mark\n    3\n  end"
               else
                 "def #{method_side}mark(name = 1)\n    name\n  end"
               end
      call = "mark"
      call = is_getter || !hides ? "mark" : ["mark", "mark(1)", "mark 1"].sample(@random)
      statement = if relation == "with-super"
                    "super() { #{call} }"
                  elsif relation == "with-previous-def"
                    "previous_def() { #{call} }"
                  elsif runs_with
                    "configure { #{call} }"
                  elsif in_block
                    ["1.times { #{call} }", "[1].each { #{call} }", "{1, 2}.map { #{call} }"].sample(@random)
                  else
                    call
                  end
      takes_block = relation.in?("with-super", "with-previous-def") ? "(&)" : ""
      yields = relation == "with-expression" ? %({{ "with Marker.new yield".id }}) : "with Marker.new yield"
      body = "def #{body_side}go#{takes_block}\n    #{statement}\n    1\n  end"
      text = case relation
             when "none"              then "class Foo\n  #{body}\nend"
             when "own"               then "class Foo\n  #{method}\n\n  #{body}\nend"
             when "parent"            then "class Base\n  #{method}\nend\n\nclass Foo < Base\n  #{body}\nend"
             when "included"          then "module Marks\n  #{method}\nend\n\nclass Foo\n  include Marks\n\n  #{body}\nend"
             when "includer"          then "module Runs\n  #{body}\nend\n\nclass Foo\n  include Runs\n\n  #{method}\nend"
             when "extender"          then "module Runs\n  #{body}\nend\n\nclass Foo\n  extend Runs\n\n  #{method}\nend"
             when "subclass"          then "abstract class Base\n  #{body}\nend\n\nclass Foo < Base\n  #{method}\nend"
             when "generic-subclass"  then "abstract class Base(T)\n  #{body}\nend\n\nclass Foo(U) < Base(U)\n  #{method}\nend"
             when "with-super"        then "class Marker\n  #{method}\nend\n\nclass Base\n  def go(&)\n    #{yields}\n  end\nend\n\nclass Foo < Base\n  #{body}\nend"
             when "with-previous-def" then "class Marker\n  #{method}\nend\n\nclass Foo\n  def go(&)\n    #{yields}\n  end\n\n  #{body}\nend"
             when "with-macro"        then "class Marker\n  #{method}\nend\n\nmacro run_it\n  #{yields}\nend\n\ndef configure(&)\n  run_it\nend\n\nclass Foo\n  #{body}\nend"
             else                          "class Marker\n  #{method}\nend\n\ndef configure(&)\n  #{yields}\nend\n\nclass Foo\n  #{body}\nend"
             end
      foo = relation == "generic-subclass" ? "Foo(Int32)" : "Foo"
      receiver = body_side == "self." || relation == "extender" ? foo : "#{foo}.new"
      written = writes_bounds ? "@[Bounds(x: 1..2)]" : "@[{{ name }}]"
      make = ->(annotation_text : String) do
        "macro mark(name = Deprecated)\n#{annotation_text}  y = 1\nend\n\n#{text}#{is_called ? "\n\np(#{receiver}.go#{takes_block.empty? ? "" : " { 1 }"})" : ""}\n"
      end
      expected = !hides && writes_bounds && is_called ? "R" : "A"
      expected_docs = "A"
      ShapeCase.new(@id, "shared-name", writes_bounds ? "WritesBounds" : "ComputedName",
        "#{relation} body=#{body_side.empty? ? "instance" : "class"} method=#{method_side.empty? ? "instance" : "class"} block=#{in_block}",
        is_called, expected, expected_docs, make.call("  #{written}\n"), make.call(""))
    end

    private def body_end : ShapeCase
      opener = ["module Mine", "class Mine", "struct Mine", "class Mine(T)", "abstract class Mine"].sample(@random)
      shape = %w(plain empty-macro reopened nested after-method).sample(@random)
      kind, item, expected = [
        {"OwnAnnotation", "@[Note]", "A"},
        {"OwnBounds", "@[Bounds(x: 1..2)]", "A"},
        {"OwnBoundsBare", "@[Bounds]", "A"},
        {"Real", "@[::Bounds(x: 1..2)]", "R"},
        {"RealBare", "@[ ::Bounds ]", "R"},
        {"Unknown", "@[NoSuchAnnotation]", "U"},
      ].sample(@random)
      own = "  annotation Note\n  end\n\n  annotation Bounds\n  end\n"
      make = ->(text : String) do
        case shape
        when "plain"       then "#{opener}\n#{own}\n  #{text}\nend\n"
        when "empty-macro" then "#{opener}\n#{own}\n  macro nothing\n  end\n\n  #{text}\n  nothing\nend\n"
        when "reopened"    then "#{opener}\n#{own}end\n\n#{opener}\n  #{text}\nend\n"
        when "nested"      then "#{opener}\n#{own}\n  module Inner\n    #{text}\n  end\nend\n"
        else                    "#{opener}\n#{own}\n  def self.read\n    1\n  end\n\n  #{text}\nend\n\ndef after\n  2\nend\n\np after\n"
        end
      end
      ShapeCase.new(@id, "body-end", kind, "#{shape} #{opener.split.first(2).join('-')}", false, expected, kind == "Unknown" ? "A" : expected, make.call(item), make.call(""))
    end

    private def inherited_parameter : ShapeCase
      is_module = @random.next_bool
      passed = ["U", "Array(U)", "{U, Int32}", "Int32", "String"].sample(@random)
      levels = 1 + @random.rand(3)
      side = @random.next_bool ? "" : "self."
      # How the restriction uses the name, and the rule each accepts when
      # the parent is given Int32 or String.
      form, rule = [{"T", ":non_nil"}, {"T?", ":nilable"}, {"Array(T)", "1..2"}, {"Array(T)?", ":nilable"}, {"Array(Array(T))", "1..2"}].sample(@random)
      is_open = passed.includes?('U')
      text = String.build do |io|
        parent = is_module ? "Level0(#{passed})" : "Level0(#{passed})"
        io << (is_module ? "module Level0(T)\nend\n\n" : "class Level0(T)\nend\n\n")
        (1...levels).each do |level|
          io << (is_module ? "module Level#{level}(U)\n  include #{parent}\nend\n\n" : "class Level#{level}(U) < #{parent}\nend\n\n")
          parent = "Level#{level}(U)"
        end
        io << (is_module ? "class Sub(U)\n  include #{parent}\n\n" : "class Sub(U) < #{parent}\n")
        io << "RULE"
        io << "  def #{side}take(x : #{form}) : Nil\n  end\nend\n"
      end
      ShapeCase.new(@id, "inherited-parameter", is_open ? "Open" : "Concrete",
        "#{is_module ? "module" : "class"} passed=#{passed} levels=#{levels} form=#{form}", false,
        is_open ? "T" : "A", is_open ? "T" : "A", text.sub("RULE", "  @[Bounds(x: #{rule})]\n"), text.sub("RULE", ""))
    end
  end
end
