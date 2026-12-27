require "../../spec_helper"

private THREAD_LOCAL_WITHOUT_WRITE = "@[ThreadLocal] must precede a statement that writes a class variable, outside of any block or proc in it: put it directly on the class variable write"

# A class whose method `mark` has the given body, then *last_statement*, and a
# call to it.
private def thread_local_example(body : String, extra_method : String = "", last_statement : String = "@@later = 3") : String
  <<-CRYSTAL
    class Example
      @@ready = true
      @@flag : Int32? = nil
      @@other : Int32? = 0
      @@later = 0

      macro nothing
      end

      macro setflag
        @@flag = 1
      end

      macro setflag_or
        @@flag ||= 1
      end

      macro setflag_and
        @@flag &&= 1
      end

      def self.run(&)
        yield
      end

      def self.capture(&block : -> Int32)
        block
      end

      def self.sink(value)
        value
      end

      def self.writeflag
        @@flag = 1
      end

      #{extra_method}

      def self.mark
        #{body}
        #{last_statement}
      end
    end
    Example.mark
    CRYSTAL
end

private def expect_only_flag_thread_local(body : String, extra_method : String = "") : Nil
  vars = semantic(thread_local_example(body, extra_method)).program.types["Example"].class_vars
  vars.select { |_, var| var.thread_local? }.keys.should eq(["@@flag"])
end

# A class with *place* in its body, and *statements* where that has `%s`.
private def in_place(place : String, statements : String) : String
  <<-CRYSTAL
    class Example
      @@ready = true
      @@flag : Int32? = nil
      @@other : Int32? = 0

      def self.run(&)
        yield
      end

      def self.capture(&block : -> Int32)
        block
      end

      #{place.sub("%s", statements)}
    end
    CRYSTAL
end

private def thread_local_class_vars(code : String) : Array(String)
  vars = semantic(code).program.types["Example"].as(Crystal::ClassVarContainer).class_vars
  vars.select { |_, var| var.thread_local? }.keys
end

# Expects the error at the first `@[ThreadLocal]` of *code*, whatever calls
# lead to it.
private def expect_error_at_thread_local(code : String, message : String) : Nil
  error = expect_raises(Crystal::TypeException) { semantic code }
  while (inner = error.inner).is_a?(Crystal::TypeException)
    error = inner
  end
  error.message.should eq(message)
  # A macro's output has lines and columns of its own.
  return if error.@filename.is_a?(VirtualFile)

  before = code[0, code.index!("@[ThreadLocal]")]
  {error.line_number, error.column_number}.should eq({before.count('\n') + 1, before.size - (before.rindex('\n') || -1)})
end

private def expect_thread_local_error(body : String, message : String, last_statement : String = "@@later = 3") : Nil
  expect_error_at_thread_local(thread_local_example(body, last_statement: last_statement), message)
end

describe "Semantic: annotation" do
  it "declares annotation" do
    result = semantic(<<-CRYSTAL)
      annotation Foo
      end
      CRYSTAL

    type = result.program.types["Foo"]
    type.should be_a(AnnotationType)
    type.name.should eq("Foo")
  end

  describe "arguments" do
    describe "#args" do
      it "returns an empty TupleLiteral if there are none defined" do
        assert_type(<<-CRYSTAL) { int32 }
          annotation Foo
          end

          @[Foo]
          module Moo
          end

          {% if (pos_args = Moo.annotation(Foo).args) && pos_args.is_a? TupleLiteral && pos_args.empty? %}
            1
          {% else %}
            'a'
          {% end %}
          CRYSTAL
      end

      it "returns a TupleLiteral if there are positional arguments defined" do
        assert_type(<<-CRYSTAL) { int32 }
          annotation Foo
          end

          @[Foo(1, "foo", true)]
            module Moo
          end

          {% if Moo.annotation(Foo).args == {1, "foo", true} %}
            1
          {% else %}
            'a'
          {% end %}
          CRYSTAL
      end
    end

    describe "#named_args" do
      it "returns an empty NamedTupleLiteral if there are none defined" do
        assert_type(<<-CRYSTAL) { int32 }
          annotation Foo
          end

          @[Foo]
          module Moo
          end

          {% if (args = Moo.annotation(Foo).named_args) && args.is_a? NamedTupleLiteral && args.empty? %}
            1
          {% else %}
            'a'
          {% end %}
          CRYSTAL
      end

      it "returns a NamedTupleLiteral if there are named arguments defined" do
        assert_type(<<-CRYSTAL) { int32 }
          annotation Foo
          end

          @[Foo(extra: "three", "foo": 99)]
            module Moo
          end

          {% if Moo.annotation(Foo).named_args == {extra: "three", foo: 99} %}
            1
          {% else %}
            'a'
          {% end %}
          CRYSTAL
      end
    end

    it "returns a correctly with named and positional args" do
      assert_type(<<-CRYSTAL) { int32 }
        annotation Foo
        end

        @[Foo(1, "foo", true, foo: "bar", "cat": 0..0)]
          module Moo
        end

        {% if Moo.annotation(Foo).args == {1, "foo", true} && Moo.annotation(Foo).named_args == {foo: "bar", cat: 0..0} %}
          1
        {% else %}
          'a'
        {% end %}
        CRYSTAL
    end
  end

  describe "#annotations" do
    describe "all types" do
      it "returns an empty array if there are none defined" do
        assert_type(<<-CRYSTAL) { int32 }
          annotation Foo; end

          module Moo
          end

          {% if Moo.annotations.empty? %}
            1
          {% else %}
            'a'
          {% end %}
          CRYSTAL
      end

      it "finds annotations on a module" do
        assert_type(<<-CRYSTAL) { int32 }
          annotation Foo; end
          annotation Bar; end

          @[Foo]
          @[Bar]
          module Moo
          end

          {% if Moo.annotations.map(&.name.id) == [Foo.id, Bar.id] %}
            1
          {% else %}
            'a'
          {% end %}
          CRYSTAL
      end

      it "finds annotations on a class" do
        assert_type(<<-CRYSTAL) { int32 }
          annotation Foo; end
          annotation Bar; end

          @[Foo]
          @[Bar]
          class Moo
          end

          {% if Moo.annotations.map(&.name.id) == [Foo.id, Bar.id] %}
            1
          {% else %}
            'a'
          {% end %}
          CRYSTAL
      end

      it "finds annotations on a struct" do
        assert_type(<<-CRYSTAL) { int32 }
          annotation Foo; end
          annotation Bar; end

          @[Foo]
          @[Bar]
          struct Moo
          end

          {% if Moo.annotations.map(&.name.id) == [Foo.id, Bar.id] %}
            1
          {% else %}
            'a'
          {% end %}
          CRYSTAL
      end

      it "finds annotations on a enum" do
        assert_type(<<-CRYSTAL) { int32 }
          annotation Foo; end
          annotation Bar; end

          @[Foo]
          @[Bar]
          enum Moo
            A = 1
          end

          {% if Moo.annotations.map(&.name.id) == [Foo.id, Bar.id] %}
            1
          {% else %}
            'a'
          {% end %}
          CRYSTAL
      end

      it "finds annotations on a lib" do
        assert_type(<<-CRYSTAL) { int32 }
          annotation Foo; end
          annotation Bar; end

          @[Foo]
          @[Bar]
          lib Moo
            A = 1
          end

          {% if Moo.annotations.map(&.name.id) == [Foo.id, Bar.id] %}
            1
          {% else %}
            'a'
          {% end %}
          CRYSTAL
      end

      it "finds annotations in instance var (declaration)" do
        assert_type(<<-CRYSTAL) { int32 }
          annotation Foo; end
          annotation Bar; end

          class Moo
            @[Foo]
            @[Bar]
            @x : Int32 = 1

            def foo
              {% if @type.instance_vars.first.annotations.size == 2 %}
                1
              {% else %}
                'a'
              {% end %}
            end
          end

          Moo.new.foo
          CRYSTAL
      end

      it "finds annotations in instance var (declaration, generic)" do
        assert_type(<<-CRYSTAL) { int32 }
          annotation Foo; end
          annotation Bar; end

          class Moo(T)
            @[Foo]
            @[Bar]
            @x : T

            def initialize(@x : T)
            end

            def foo
              {% if @type.instance_vars.first.annotations.size == 2 %}
                1
              {% else %}
                'a'
              {% end %}
            end
          end

          Moo.new(1).foo
          CRYSTAL
      end

      it "adds annotations on def" do
        assert_type(<<-CRYSTAL) { int32 }
          annotation Foo; end
          annotation Bar; end

          class Moo
            @[Foo]
            @[Bar]
            def foo
            end
          end

          {% if Moo.methods.first.annotations.size == 2 %}
            1
          {% else %}
            'a'
          {% end %}
          CRYSTAL
      end

      it "finds annotations in generic parent (#7885)" do
        assert_type(<<-CRYSTAL) { int32 }
          annotation Foo; end
          annotation Bar; end

          @[Foo(1)]
          @[Bar(2)]
          class Parent(T)
          end

          class Child < Parent(Int32)
          end

          {% if Child.superclass.annotations.map(&.[0]) == [1, 2] %}
            1
          {% else %}
            'a'
          {% end %}
          CRYSTAL
      end

      it "find annotations on method parameters" do
        assert_type(<<-CRYSTAL) { int32 }
          annotation Foo; end
          annotation Bar; end

          class Moo
            def foo(@[Foo] @[Bar] value)
            end
          end

          {% if Moo.methods.first.args.first.annotations.size == 2 %}
            1
          {% else %}
            'a'
          {% end %}
          CRYSTAL
      end
    end

    describe "of a specific type" do
      it "returns an empty array if there are none defined" do
        assert_type(<<-CRYSTAL) { int32 }
          annotation Foo
          end

          module Moo
          end

          {% if Moo.annotations(Foo).size == 0 %}
            1
          {% else %}
            'a'
          {% end %}
          CRYSTAL
      end

      it "finds annotations on a module" do
        assert_type(<<-CRYSTAL) { int32 }
          annotation Foo
          end

          @[Foo]
          @[Foo]
          module Moo
          end

          {% if Moo.annotations(Foo).size == 2 %}
            1
          {% else %}
            'a'
          {% end %}
          CRYSTAL
      end

      it "uses annotations value, positional" do
        assert_type(<<-CRYSTAL) { int32 }
          annotation Foo
          end

          @[Foo(1)]
          @[Foo(2)]
          module Moo
          end

          {% if Moo.annotations(Foo)[0][0] == 1 && Moo.annotations(Foo)[1][0] == 2 %}
            1
          {% else %}
            'a'
          {% end %}
          CRYSTAL
      end

      it "uses annotations value, keyword" do
        assert_type(<<-CRYSTAL) { int32 }
          annotation Foo
          end

          @[Foo(x: 1)]
          @[Foo(x: 2)]
          module Moo
          end

          {% if Moo.annotations(Foo)[0][:x] == 1 && Moo.annotations(Foo)[1][:x] == 2 %}
            1
          {% else %}
            'a'
          {% end %}
          CRYSTAL
      end

      it "finds annotations in class" do
        assert_type(<<-CRYSTAL) { int32 }
          annotation Foo
          end

          @[Foo]
          @[Foo]
          @[Foo]
          class Moo
          end

          {% if Moo.annotations(Foo).size == 3 %}
            1
          {% else %}
            'a'
          {% end %}
          CRYSTAL
      end

      it "finds annotations in struct" do
        assert_type(<<-CRYSTAL) { int32 }
          annotation Foo
          end

          @[Foo]
          @[Foo]
          @[Foo]
          @[Foo]
          struct Moo
          end

          {% if Moo.annotations(Foo).size == 4 %}
            1
          {% else %}
            'a'
          {% end %}
          CRYSTAL
      end

      it "finds annotations in enum" do
        assert_type(<<-CRYSTAL) { int32 }
          annotation Foo
          end

          @[Foo]
          enum Moo
            A = 1
          end

          {% if Moo.annotations(Foo).size == 1 %}
            1
          {% else %}
            'a'
          {% end %}
          CRYSTAL
      end

      it "finds annotations in lib" do
        assert_type(<<-CRYSTAL) { int32 }
          annotation Foo
          end

          @[Foo]
          @[Foo]
          lib Moo
            A = 1
          end

          {% if Moo.annotations(Foo).size == 2 %}
            1
          {% else %}
            'a'
          {% end %}
          CRYSTAL
      end

      it "can't find annotations in instance var" do
        assert_type(<<-CRYSTAL) { char }
          annotation Foo
          end

          class Moo
            @x : Int32 = 1

            def foo
              {% unless @type.instance_vars.first.annotations(Foo).empty? %}
                1
              {% else %}
                'a'
              {% end %}
            end
          end

          Moo.new.foo
          CRYSTAL
      end

      it "can't find annotations in instance var, when other annotations are present" do
        assert_type(<<-CRYSTAL) { char }
          annotation Foo
          end

          annotation Bar
          end

          class Moo
            @[Bar]
            @x : Int32 = 1

            def foo
              {% unless @type.instance_vars.first.annotations(Foo).empty? %}
                1
              {% else %}
                'a'
              {% end %}
            end
          end

          Moo.new.foo
          CRYSTAL
      end

      it "finds annotations in instance var (declaration)" do
        assert_type(<<-CRYSTAL) { int32 }
          annotation Foo
          end

          class Moo
            @[Foo]
            @[Foo]
            @x : Int32 = 1

            def foo
              {% if @type.instance_vars.first.annotations(Foo).size == 2 %}
                1
              {% else %}
                'a'
              {% end %}
            end
          end

          Moo.new.foo
          CRYSTAL
      end

      it "finds annotations in instance var (declaration, generic)" do
        assert_type(<<-CRYSTAL) { int32 }
          annotation Foo
          end

          class Moo(T)
            @[Foo]
            @x : T

            def initialize(@x : T)
            end

            def foo
              {% if @type.instance_vars.first.annotations(Foo).size == 1 %}
                1
              {% else %}
                'a'
              {% end %}
            end
          end

          Moo.new(1).foo
          CRYSTAL
      end

      it "collects annotations values in type" do
        assert_type(<<-CRYSTAL) { int32 }
          annotation Foo
          end

          @[Foo(1)]
          module Moo
          end

          @[Foo(2)]
          module Moo
          end

          {% if Moo.annotations(Foo)[0][0] == 1 && Moo.annotations(Foo)[1][0] == 2 %}
            1
          {% else %}
            'a'
          {% end %}
          CRYSTAL
      end

      it "overrides annotations value in type" do
        assert_type(<<-CRYSTAL) { int32 }
          annotation Foo
          end

          class Moo
            @[Foo(1)]
            @x : Int32 = 1
          end

          class Moo
            @[Foo(2)]
            @x : Int32 = 1

            def foo
              {% if @type.instance_vars.first.annotations(Foo).size == 1 && @type.instance_vars.first.annotations(Foo)[0][0] == 2 %}
                1
              {% else %}
                'a'
              {% end %}
            end
          end

          Moo.new.foo
          CRYSTAL
      end

      it "adds annotations on def" do
        assert_type(<<-CRYSTAL) { int32 }
          annotation Foo
          end

          class Moo
            @[Foo]
            @[Foo]
            def foo
            end
          end

          {% if Moo.methods.first.annotations(Foo).size == 2 %}
            1
          {% else %}
            'a'
          {% end %}
          CRYSTAL
      end

      it "can't find annotations on def" do
        assert_type(<<-CRYSTAL) { char }
          annotation Foo
          end

          class Moo
            def foo
            end
          end

          {% unless Moo.methods.first.annotations(Foo).empty? %}
            1
          {% else %}
            'a'
          {% end %}
          CRYSTAL
      end

      it "can't find annotations on def, when other annotations are present" do
        assert_type(<<-CRYSTAL) { char }
          annotation Foo
          end

          annotation Bar
          end

          class Moo
            @[Bar]
            def foo
            end
          end

          {% unless Moo.methods.first.annotations(Foo).empty? %}
            1
          {% else %}
            'a'
          {% end %}
          CRYSTAL
      end

      it "finds annotations in generic parent (#7885)" do
        assert_type(<<-CRYSTAL) { int32 }
          annotation Ann
          end

          @[Ann(1)]
          class Parent(T)
          end

          class Child < Parent(Int32)
          end

          {{ Child.superclass.annotations(Ann)[0][0] }}
          CRYSTAL
      end

      it "find annotations on method parameters" do
        assert_type(<<-CRYSTAL) { int32 }
          annotation Foo; end
          annotation Bar; end

          class Moo
            def foo(@[Foo] @[Bar] value)
            end
          end

          {% if Moo.methods.first.args.first.annotations(Foo).size == 1 %}
            1
          {% else %}
            'a'
          {% end %}
          CRYSTAL
      end
    end
  end

  describe "#annotation" do
    it "can't find annotation in module" do
      assert_type(<<-CRYSTAL) { char }
        annotation Foo
        end

        module Moo
        end

        {% if Moo.annotation(Foo) %}
          1
        {% else %}
          'a'
        {% end %}
        CRYSTAL
    end

    it "can't find annotation in module, when other annotations are present" do
      assert_type(<<-CRYSTAL) { char }
        annotation Foo
        end

        annotation Bar
        end

        @[Bar]
        module Moo
        end

        {% if Moo.annotation(Foo) %}
          1
        {% else %}
          'a'
        {% end %}
        CRYSTAL
    end

    it "finds annotation in module" do
      assert_type(<<-CRYSTAL) { int32 }
        annotation Foo
        end

        @[Foo]
        module Moo
        end

        {% if Moo.annotation(Foo) %}
          1
        {% else %}
          'a'
        {% end %}
        CRYSTAL
    end

    it "uses annotation value, positional" do
      assert_type(<<-CRYSTAL) { int32 }
        annotation Foo
        end

        @[Foo(1)]
        module Moo
        end

        {% if Moo.annotation(Foo)[0] == 1 %}
          1
        {% else %}
          'a'
        {% end %}
        CRYSTAL
    end

    it "uses annotation value, keyword" do
      assert_type(<<-CRYSTAL) { int32 }
        annotation Foo
        end

        @[Foo(x: 1)]
        module Moo
        end

        {% if Moo.annotation(Foo)[:x] == 1 %}
          1
        {% else %}
          'a'
        {% end %}
        CRYSTAL
    end

    it "finds annotation in class" do
      assert_type(<<-CRYSTAL) { int32 }
        annotation Foo
        end

        @[Foo]
        class Moo
        end

        {% if Moo.annotation(Foo) %}
          1
        {% else %}
          'a'
        {% end %}
        CRYSTAL
    end

    it "finds annotation in struct" do
      assert_type(<<-CRYSTAL) { int32 }
        annotation Foo
        end

        @[Foo]
        struct Moo
        end

        {% if Moo.annotation(Foo) %}
          1
        {% else %}
          'a'
        {% end %}
        CRYSTAL
    end

    it "finds annotation in enum" do
      assert_type(<<-CRYSTAL) { int32 }
        annotation Foo
        end

        @[Foo]
        enum Moo
          A = 1
        end

        {% if Moo.annotation(Foo) %}
          1
        {% else %}
          'a'
        {% end %}
        CRYSTAL
    end

    it "finds annotation in lib" do
      assert_type(<<-CRYSTAL) { int32 }
        annotation Foo
        end

        @[Foo]
        lib Moo
          A = 1
        end

        {% if Moo.annotation(Foo) %}
          1
        {% else %}
          'a'
        {% end %}
        CRYSTAL
    end

    it "can't find annotation in instance var" do
      assert_type(<<-CRYSTAL) { char }
        annotation Foo
        end

        class Moo
          @x : Int32 = 1

          def foo
            {% if @type.instance_vars.first.annotation(Foo) %}
              1
            {% else %}
              'a'
            {% end %}
          end
        end

        Moo.new.foo
        CRYSTAL
    end

    it "can't find annotation in instance var, when other annotations are present" do
      assert_type(<<-CRYSTAL) { char }
        annotation Foo
        end

        annotation Bar
        end

        class Moo
          @[Bar]
          @x : Int32 = 1

          def foo
            {% if @type.instance_vars.first.annotation(Foo) %}
              1
            {% else %}
              'a'
            {% end %}
          end
        end

        Moo.new.foo
        CRYSTAL
    end

    it "finds annotation in instance var (declaration)" do
      assert_type(<<-CRYSTAL) { int32 }
        annotation Foo
        end

        class Moo
          @[Foo]
          @x : Int32 = 1

          def foo
            {% if @type.instance_vars.first.annotation(Foo) %}
              1
            {% else %}
              'a'
            {% end %}
          end
        end

        Moo.new.foo
        CRYSTAL
    end

    it "finds annotation in instance var (assignment)" do
      assert_type(<<-CRYSTAL) { int32 }
        annotation Foo
        end

        class Moo
          @[Foo]
          @x = 1

          def foo
            {% if @type.instance_vars.first.annotation(Foo) %}
              1
            {% else %}
              'a'
            {% end %}
          end
        end

        Moo.new.foo
        CRYSTAL
    end

    it "finds annotation in instance var (declaration, generic)" do
      assert_type(<<-CRYSTAL) { int32 }
        annotation Foo
        end

        class Moo(T)
          @[Foo]
          @x : T

          def initialize(@x : T)
          end

          def foo
            {% if @type.instance_vars.first.annotation(Foo) %}
              1
            {% else %}
              'a'
            {% end %}
          end
        end

        Moo.new(1).foo
        CRYSTAL
    end

    it "overrides annotation value in type" do
      assert_type(<<-CRYSTAL) { int32 }
        annotation Foo
        end

        @[Foo(1)]
        module Moo
        end

        @[Foo(2)]
        module Moo
        end

        {% if Moo.annotation(Foo)[0] == 2 %}
          1
        {% else %}
          'a'
        {% end %}
        CRYSTAL
    end

    it "overrides annotation in instance var" do
      assert_type(<<-CRYSTAL) { int32 }
        annotation Foo
        end

        class Moo
          @[Foo(1)]
          @x : Int32 = 1
        end

        class Moo
          @[Foo(2)]
          @x : Int32 = 1

          def foo
            {% if @type.instance_vars.first.annotation(Foo)[0] == 2 %}
              1
            {% else %}
              'a'
            {% end %}
          end
        end

        Moo.new.foo
        CRYSTAL
    end

    it "errors if annotation doesn't exist" do
      assert_error <<-CRYSTAL, "undefined constant DoesntExist"
        @[DoesntExist]
        class Moo
        end
        CRYSTAL
    end

    it "errors if annotation doesn't point to an annotation type" do
      assert_error <<-CRYSTAL, "Int32 is not an annotation, it's a struct"
        @[Int32]
        class Moo
        end
        CRYSTAL
    end

    it "errors if using annotation other than ThreadLocal for class vars" do
      assert_error <<-CRYSTAL, "class variables can only be annotated with ThreadLocal"
        annotation Foo
        end

        class Moo
          @[Foo]
          @@x = 0
        end
        CRYSTAL
    end

    it "adds annotation on def" do
      assert_type(<<-CRYSTAL) { int32 }
        annotation Foo
        end

        class Moo
          @[Foo]
          def foo
          end
        end

        {% if Moo.methods.first.annotation(Foo) %}
          1
        {% else %}
          'a'
        {% end %}
        CRYSTAL
    end

    it "can't find annotation on def" do
      assert_type(<<-CRYSTAL) { char }
        annotation Foo
        end

        class Moo
          def foo
          end
        end

        {% if Moo.methods.first.annotation(Foo) %}
          1
        {% else %}
          'a'
        {% end %}
        CRYSTAL
    end

    it "can't find annotation on def, when other annotations are present" do
      assert_type(<<-CRYSTAL) { char }
        annotation Foo
        end

        annotation Bar
        end

        class Moo
          @[Bar]
          def foo
          end
        end

        {% if Moo.methods.first.annotation(Foo) %}
          1
        {% else %}
          'a'
        {% end %}
        CRYSTAL
    end

    it "errors if using invalid annotation on fun" do
      assert_error <<-CRYSTAL, "funs can only be annotated with: NoInline, AlwaysInline, Naked, ReturnsTwice, Raises, CallConvention"
        annotation Foo
        end

        @[Foo]
        fun foo : Void
        end
        CRYSTAL
    end

    it "doesn't carry link annotation from lib to fun" do
      assert_no_errors <<-CRYSTAL
        @[Link("foo")]
        lib LibFoo
          fun foo
        end
        CRYSTAL
    end

    it "finds annotation in generic parent (#7885)" do
      assert_type(<<-CRYSTAL) { int32 }
        annotation Ann
        end

        @[Ann(1)]
        class Parent(T)
        end

        class Child < Parent(Int32)
        end

        {{ Child.superclass.annotation(Ann)[0] }}
        CRYSTAL
    end

    it "finds annotation on method arg" do
      assert_type(<<-CRYSTAL) { int32 }
        annotation Ann; end

        def foo(
          @[Ann] foo : Int32
        )
        end

        {% if @top_level.methods.find(&.name.==("foo")).args.first.annotation(Ann) %}
          1
        {% else %}
          'a'
        {% end %}
        CRYSTAL
    end

    it "finds annotation on method splat arg" do
      assert_type(<<-CRYSTAL) { int32 }
        annotation Ann; end

        def foo(
          id : Int32,
          @[Ann] *nums : Int32
        )
        end

        {% if @top_level.methods.find(&.name.==("foo")).args[1].annotation(Ann) %}
          1
        {% else %}
          'a'
        {% end %}
        CRYSTAL
    end

    it "finds annotation on method double splat arg" do
      assert_type(<<-CRYSTAL) { int32 }
        annotation Ann; end

        def foo(
          id : Int32,
          @[Ann] **nums
        )
        end

        {% if @top_level.methods.find(&.name.==("foo")).double_splat.annotation(Ann) %}
          1
        {% else %}
          'a'
        {% end %}
        CRYSTAL
    end

    it "finds annotation on an restricted method block arg" do
      assert_type(<<-CRYSTAL) { int32 }
        annotation Ann; end

        def foo(
          id : Int32,
          @[Ann] &block : Int32 ->
        )
          yield 10
        end

        {% if @top_level.methods.find(&.name.==("foo")).block_arg.annotation(Ann) %}
          1
        {% else %}
          'a'
        {% end %}
        CRYSTAL
    end
  end

  it "errors when annotate instance variable in subclass" do
    assert_error <<-CRYSTAL, "can't annotate @x in Child because it was first defined in Base"
      annotation Foo
      end

      class Base
        @x : Nil
      end

      class Child < Base
        @[Foo]
        @x : Nil
      end
      CRYSTAL
  end

  it "errors if wanting to add type inside annotation (1) (#8614)" do
    assert_error <<-CRYSTAL, "can't declare type inside annotation Ann"
      annotation Ann
      end

      class Ann::Foo
      end

      Ann::Foo.new
      CRYSTAL
  end

  it "errors if wanting to add type inside annotation (2) (#8614)" do
    assert_error <<-CRYSTAL, "can't declare type inside annotation Ann"
      annotation Ann
      end

      class Ann::Foo::Bar
      end

      Ann::Foo::Bar.new
      CRYSTAL
  end

  it "doesn't bleed annotation from class into class variable (#8314)" do
    assert_no_errors <<-CRYSTAL
      annotation Attr; end

      @[Attr]
      class Bar
        @@x = 0
      end
      CRYSTAL
  end
end

describe Crystal::TopLevelVisitor do
  describe "#visit" do
    it "accepts lib declarations without annotations" do
      assert_no_errors "lib LibX; type Handle = Int32; union Value; i : Int32; end; end"
    end

    context "at the boundary with defined annotations" do
      it "accepts lib types and unions" do
        assert_no_errors <<-CRYSTAL
          annotation Tag; end
          lib LibX
            @[Tag]
            type Handle = Int32

            @[Tag]
            union Value
              i : Int32
            end
          end
          CRYSTAL
      end
    end

    context "just past the boundary with an invalid annotation name" do
      it "rejects an unknown annotation on a lib type" do
        expect_raises(Crystal::TypeException, "undefined constant NoSuchAnnotation") do
          semantic "lib LibX; @[NoSuchAnnotation]; type Handle = Int32; end"
        end
      end

      it "rejects an unknown annotation on a lib union" do
        assert_error "lib LibX; @[NoSuchAnnotation]; union Value; i : Int32; end; end", "undefined constant NoSuchAnnotation"
      end

      it "rejects an ordinary type on a lib type" do
        assert_error "lib LibX; @[Int32]; type Handle = Int32; end", "Int32 is not an annotation, it's a struct"
      end

      it "rejects an ordinary type on a lib union" do
        assert_error "lib LibX; @[Int32]; union Value; i : Int32; end; end", "Int32 is not an annotation, it's a struct"
      end
    end
  end
end

describe Crystal::MainVisitor do
  describe "#visit_body" do
    it "keeps the selection within a yielded block" do
      expect_only_flag_thread_local("run { @[ThreadLocal]; (1; @@flag = 1) }")
    end

    context "at the boundary" do
      it "allows a captured block to end with the selected group" do
        expect_only_flag_thread_local("capture { @[ThreadLocal]; (1; @@flag = 1) }")
      end
    end

    context "just past the boundary" do
      it "refuses a dangling tag in a captured block" do
        expect_raises(Crystal::TypeException, THREAD_LOCAL_WITHOUT_WRITE) { semantic thread_local_example("capture { 1; @[ThreadLocal] }; @@flag = 1") }
      end
    end
  end

  describe "#end_visit_any" do
    it "takes a tag before a group" do
      expect_only_flag_thread_local("@[ThreadLocal]; (1; @@flag = 1)")
    end

    context "at the boundary" do
      it "takes a tag on the last write in a group" do
        expect_only_flag_thread_local("(1; @[ThreadLocal]; @@flag = 1)")
      end
    end

    context "just past the boundary" do
      it "refuses a tag at the end of a group in a value" do
        expect_raises(Crystal::TypeException, THREAD_LOCAL_WITHOUT_WRITE) { semantic thread_local_example("x = (1; @[ThreadLocal]); @@flag = 1") }
      end
    end
  end

  describe "#visit" do
    it "accepts a plain local declaration" do
      assert_type("value : Int32; value = 1") { int32 }
    end

    context "at the boundary with a defined annotation" do
      it "preserves the declared local type" do
        assert_type("annotation Tag; end; @[Tag]; value : Int32; value = 1") { int32 }
        assert_type("annotation Tag; end; @[Tag]; value = uninitialized Int32; value = 1") { int32 }
      end
    end

    context "just past the boundary with an unknown annotation" do
      it "rejects it on a local type declaration" do
        expect_raises(Crystal::TypeException, "undefined constant NoSuchAnnotation") do
          semantic "@[NoSuchAnnotation]; value : Int32"
        end
      end

      it "rejects it on an uninitialized local" do
        assert_error "@[NoSuchAnnotation]; value = uninitialized Int32", "undefined constant NoSuchAnnotation"
      end
    end

    [
      {"value = false", "value = true", :bool},
      {"value = false", "value ||= true", :bool},
      {"value = true", "value &&= false", :bool},
      {"value = 0", "value = 1 if true", :int32},
      {"value = 0", "value = 1 unless false", :int32},
      {"value = false", "value ||= true if true", :bool},
      {"value = true", "value &&= false if true", :bool},
      {"value = false", "value ||= true unless false", :bool},
      {"value = true", "value &&= false unless false", :bool},
    ].each do |initial, assignment, expected_type|
      context "with a local assignment `#{assignment}`" do
        it "rejects an unknown annotation" do
          error = expect_raises(Crystal::TypeException) do
            semantic "#{initial}; @[NoSuchAnnotation]; #{assignment}"
          end
          error.message.should eq("undefined constant NoSuchAnnotation")
        end

        it "rejects an ordinary type as an annotation" do
          error = expect_raises(Crystal::TypeException) do
            semantic "#{initial}; @[Int32]; #{assignment}"
          end
          error.message.should eq("Int32 is not an annotation, it's a struct")
        end

        it "preserves the next read's type with an omitted or locally defined tag" do
          untagged = "#{initial}; #{assignment}; value"
          tagged = <<-CRYSTAL
            module Container
              annotation Tag; end
              @@count = 1

              def self.read
                #{initial}
                @[Tag]
                #{assignment}
                @@count
                value
              end
            end
            Container.read
            CRYSTAL

          if expected_type == :int32
            assert_type(untagged) { int32 }
            assert_type(tagged) { int32 }
          else
            assert_type(untagged) { bool }
            assert_type(tagged) { bool }
          end
        end
      end
    end

    it "keeps both local tags off the postfix condition and the next statement" do
      assert_type(<<-CRYSTAL) { int32 }
        class Example
          annotation Tag; end
          @@enabled = true
          @@count = 1

          def self.read
            value = 0
            @[Tag]
            @[Tag]
            value = 1 if @@enabled
            @@count
            value
          end
        end
        Example.read
        CRYSTAL
    end

    it "reports the annotation before an invalid postfix condition" do
      error = expect_raises(Crystal::TypeException) do
        semantic "@[NoSuchAnnotation]; value = 1 if MissingCondition"
      end
      error.message.should eq("undefined constant NoSuchAnnotation")
    end

    [
      {"value = 0", "value = 1 unless", :int32},
      {"value = false", "value ||= true if", :bool},
      {"value = true", "value &&= false if", :bool},
      {"value = false", "value ||= true unless", :bool},
      {"value = true", "value &&= false unless", :bool},
    ].each do |initial, assignment, expected_type|
      context "before the condition in `#{assignment}`" do
        it "reports the first invalid tag before the condition" do
          error = expect_raises(Crystal::TypeException) do
            semantic "#{initial}; @[NoSuchAnnotation]; @[Int32]; #{assignment} MissingCondition"
          end
          error.message.should eq("undefined constant NoSuchAnnotation")
        end

        it "keeps both lexical tags off either class variable read" do
          source = <<-CRYSTAL
            class Example
              annotation Tag; end
              @@enabled = true
              @@count = 1

              def self.read
                #{initial}
                @[Tag]
                @[Tag]
                #{assignment} @@enabled
                @@count
                value
              end
            end
            Example.read
            CRYSTAL

          if expected_type == :int32
            assert_type(source) { int32 }
          else
            assert_type(source) { bool }
          end
        end
      end
    end

    # Each shape is lowered so that the write is wrapped, reordered or dropped.
    [
      "value : Int32 = 1 if true",
      "value = uninitialized Int32 unless false",
      "a, b = 1, 2 if true",
      "*_, a, b = 1, 2, 3",
      "value = 1 rescue 2 if true",
      "value = 1 ensure 2 if true",
      "value = false; value ||= true rescue false if true",
      "value = (while true; end)",
      "if MissingCondition; value = 1; end",
      "1 + 1",
    ].each do |statement|
      it "rejects an invalid annotation before `#{statement}`" do
        {
          "NoSuchAnnotation" => "undefined constant NoSuchAnnotation",
          "Int32"            => "Int32 is not an annotation, it's a struct",
        }.each do |name, message|
          error = expect_raises(Crystal::TypeException) { semantic "@[#{name}]; #{statement}" }
          error.message.should eq(message)
        end
      end
    end
  end

  describe "#visit_any" do
    [
      "value : Int32 = 1 if @@enabled",
      "a, b = 1, 2 if @@enabled",
      "*_, a = @@count, 2",
      "value = 1 rescue 2 if @@enabled",
      "sink(@@count)",
      "sink(value: @@count)",
      "sink(sink(@@count))",
      "@@count + 1",
      "@@count",
      "@@enabled && sink(1)",
      "@@enabled ? 1 : 2",
      "value = readcount",
      "value = 1; writecount",
      "sink(1); @@count = 2",
      "if @@enabled; value = 1; end; @@count = 2",
      "writecount if false",
      "@@count = 1 if @@enabled",
      "run { @@count = 1 }",
      "->{ @@count = 1 }",
    ].each do |statement|
      it "keeps a tag off the class variable inside `#{statement}`" do
        assert_type(<<-CRYSTAL, inject_primitives: true) { int32 }
          class Example
            annotation Tag; end
            @@enabled = true
            @@count = 1

            def self.run(&)
              yield
            end

            macro readcount
              @@count
            end

            macro writecount
              @@count = 1
            end

            def self.sink(value : Int32) : Int32
              value
            end

            def self.read
              @[Tag]
              #{statement}
              1
            end
          end
          Example.read
          CRYSTAL
      end
    end

    context "ThreadLocal on a statement in a method (#534)" do
      ["@@flag = 1", "@@flag ||= 1", "@@flag &&= 1", "setflag", "setflag_or", "setflag_and"].each do |write|
        [
          write,
          "if true; #{write}; end",
          "if @@ready; #{write}; end",
          "(#{write}) if @@ready",
          "value = if true; #{write}; end",
          "@@ready && (#{write})",
          "unless @@ready; #{write}; end",
          "(#{write}) unless @@ready",
          "case; when @@ready; #{write}; end",
          "while @@ready; #{write}; break; end",
          "if @@ready; #{write}; else; #{write}; end",
          "if @@ready; @[ThreadLocal]; #{write}; end",
        ].each do |statement|
          it "selects the class variable written by `#{statement}`" do
            expect_only_flag_thread_local("@[ThreadLocal]; #{statement}")
          end
        end
      end

      [
        "{% if false %} @@other = 1 {% end %}",
        "{% if flag?(:missing_flag) %} puts 1 {% end %}",
        "{% for name in [] of Nil %} @@other = 1 {% end %}",
        "{% value = 1 %}",
        "{% if false %} @[ThreadLocal] {% end %}",
        "{% if true %} @[ThreadLocal] {% end %}",
        "{% begin %} {% value = 1 %} {% end %}",
        "{% verbatim do %} {% end %}",
        "nothing",
        "nothing; {% value = 1 %}; nothing",
        "(nothing)",
        "()",
      ].each do |nothing|
        ["@@flag = 1", "@@flag = 1 if @@ready", "setflag_or"].each do |statement|
          it "keeps ThreadLocal past `#{nothing}` for `#{statement}`" do
            expect_only_flag_thread_local("@[ThreadLocal]; #{nothing}; #{statement}")
          end
        end
      end

      [
        "begin; value = 1; @@flag = value; end",
        "(value = 1; @@flag = value)",
        "(begin; value = 1; @@flag = value; end)",
        "begin; (value = 1; value); @@flag = value; end",
        "begin; @@flag = 1; @@flag = 2; end",
        "begin; value = 1; setflag; end",
        "begin; value = 1; @@flag = value; rescue; value = 2; end",
        "begin; value = 1; ensure; @@flag = 2; end",
      ].each do |group|
        it "takes `#{group}` as one statement" do
          expect_only_flag_thread_local("@[ThreadLocal]; #{group}")
        end

        ["()", "nothing", "(nothing)", "{% if false %} @@other = 1 {% end %}", "(); nothing; {% value = 1 %}"].each do |nothing|
          it "takes `#{group}` as one statement past `#{nothing}`" do
            expect_only_flag_thread_local("@[ThreadLocal]; #{nothing}; #{group}")
          end
        end

        it "takes `#{group}` as one statement after a macro that expands to the annotation" do
          ["{% begin %} @[ThreadLocal] {% end %}", "mark_next", "Example.mark_next"].each do |annotated|
            expect_only_flag_thread_local("#{annotated}; #{group}", "macro mark_next; @[ThreadLocal]; end")
          end
        end
      end

      it "takes a write in the value of an assignment to a property as one statement" do
        expect_only_flag_thread_local("@[ThreadLocal]; new.count ||= (@@flag = 1)", "def count; nil; end; def count=(value); end")
      end

      it "takes a ThreadLocal that a macro expands to" do
        expect_only_flag_thread_local("{% begin %} @[ThreadLocal] {% end %}; @@flag = 1")
      end

      it "keeps ThreadLocal from verbatim for the following write" do
        expect_only_flag_thread_local("{% verbatim do %}@[ThreadLocal]{% end %}; @@flag = 1")
      end

      it "takes the outer group after verbatim and stops at the next group" do
        expect_only_flag_thread_local("{% verbatim do %}@[ThreadLocal]{% end %}; ((1; 2); @@flag = 1); (1; @@other = 2)")
      end

      it "takes just the next statement inside the annotation's own group" do
        expect_only_flag_thread_local("begin; 1; @[ThreadLocal]; (@@other; @@flag = 1); @@other = 2; end")
        expect_only_flag_thread_local("(1; @[ThreadLocal]; @@flag = 1; @@other = 2)")
      end

      it "keeps an outer annotation past a group of empty expansions" do
        expect_only_flag_thread_local("@[ThreadLocal]; (nothing; nothing); (@@other; @@flag = 1)")
      end

      it "checks every annotation on a guarded write" do
        assert_error <<-CRYSTAL, "class variables can only be annotated with ThreadLocal"
          annotation Tag; end
          class Example
            @@flag = 0

            def self.mark
              @[ThreadLocal]
              @[Tag]
              @@flag = 1 if true
            end
          end
          Example.mark
          CRYSTAL
      end

      [
        # Only reads.
        "@@flag",
        "if @@ready; @@flag; end",
        "sink(@@flag)",
        "value = @@flag",
        "value = 1",
        "nil",
        "{% if true %} @@flag {% end %}",
        # Writes that only another scope makes.
        "run { @@flag = 1 }",
        "run { setflag }",
        "capture { @@flag = 1 }",
        "->{ @@flag = 1 }",
        "value = run { @@flag = 1 } if @@ready",
        "writeflag",
        "begin; value = 1; @@flag; end",
        "(value = 1; run { @@flag = 1 })",
      ].each do |statement|
        it "refuses ThreadLocal before `#{statement}`, which writes no class variable" do
          expect_thread_local_error("@[ThreadLocal]; #{statement}; @@flag = 2", THREAD_LOCAL_WITHOUT_WRITE)
        end
      end

      [
        "@[ThreadLocal]",
        "@@flag = 1; @[ThreadLocal]",
        "(1; @[ThreadLocal]); @@flag = 1",
        "(1; (2; @[ThreadLocal]); @@flag = 1)",
        "((1; @[ThreadLocal]); (2; @@flag = 1))",
        "(1; @[ThreadLocal]; nothing); @@flag = 1",
        "(1; @[ThreadLocal]; (nothing)); @@flag = 1",
        "begin; 1; @[ThreadLocal]; end; @@flag = 1",
        "@[ThreadLocal]; {% if false %} @@flag = 1 {% end %}",
        "@[ThreadLocal]; nothing",
        "run { @[ThreadLocal] }; @@flag = 1",
        "->{ @[ThreadLocal] }; @@flag = 1",
        "if @@ready; @[ThreadLocal]; end; @@flag = 1",
        "if @@ready; @[ThreadLocal]; else; @@flag = 1; end",
        "if @@ready; @[ThreadLocal]; else; value = 1; @@flag = 1; end",
        "if @@ready; @[ThreadLocal]; else; @@flag = 1; value = 1; end",
        "begin; @[ThreadLocal]; rescue; @@flag = 1; end",
        "while @@ready; @[ThreadLocal]; end; @@flag = 1",
      ].each do |body|
        it "refuses ThreadLocal with no statement after it in `#{body}`" do
          expect_thread_local_error(body, THREAD_LOCAL_WITHOUT_WRITE, last_statement: "")
        end
      end

      {
        "value, @@flag, @@other = 1, 2, 3"                                      => {"@@flag", "@@other"},
        "if @@ready; @@flag = 1; else; @@other = 2; end"                        => {"@@flag", "@@other"},
        "if @@ready; @@flag = 1; @@other = 2; end"                              => {"@@flag", "@@other"},
        "if @@ready; setflag; @@other ||= 2; end"                               => {"@@flag", "@@other"},
        "if @@ready; @@flag = uninitialized Int32?; @@other = 2; end"           => {"@@flag", "@@other"},
        "@@flag = @@other = 1"                                                  => {"@@other", "@@flag"},
        "if @@ready; @[ThreadLocal]; @@flag = 1; @@other = 2; end"              => {"@@flag", "@@other"},
        "{% begin %} @@flag = 1; {% if true %} @@other = 2 {% end %} {% end %}" => {"@@flag", "@@other"},
        "begin; @@flag = 1; @@other = 2; end"                                   => {"@@flag", "@@other"},
        "(@@flag = 1; @@other = 2)"                                             => {"@@flag", "@@other"},
        "(begin; @@flag = 1; @@other = 2; end)"                                 => {"@@flag", "@@other"},
        "begin; (@@flag = 1; @@other = 2); end"                                 => {"@@flag", "@@other"},
        "begin; @@flag = 1; @@other = 2; rescue; end"                           => {"@@flag", "@@other"},
        "begin; @@flag = 1; rescue; @@other = 2; end"                           => {"@@flag", "@@other"},
        "begin; @@flag = 1; ensure; @@other = 2; end"                           => {"@@flag", "@@other"},
        "nothing; begin; @@flag = 1; @@other = 2; end"                          => {"@@flag", "@@other"},
        "(); (@@flag = 1; @@other = 2)"                                         => {"@@flag", "@@other"},
        "{% if false %} 1 {% end %}; (@@flag = 1; @@other = 2)"                 => {"@@flag", "@@other"},
      }.each do |statement, (first, second)|
        it "refuses one ThreadLocal for the two class variables of `#{statement}`" do
          expect_thread_local_error("@[ThreadLocal]; #{statement}",
            "@[ThreadLocal] applies to one class variable, but the next statement writes #{first} and #{second}: put one annotation directly on each class variable write")
        end
      end

      it "refuses one ThreadLocal of a macro for the two class variables of a group" do
        ["{% begin %} @[ThreadLocal] {% end %}", "mark_next"].each do |annotated|
          assert_error thread_local_example("#{annotated}; (@@flag = 1; @@other = 2)", "macro mark_next; @[ThreadLocal]; end"),
            "@[ThreadLocal] applies to one class variable, but the next statement writes @@flag and @@other: put one annotation directly on each class variable write"
        end
      end

      # Each place that holds a list of statements, with the list at `%s`.
      {
        "a method"                                   => "def self.mark; %s; end; Example.mark",
        "a branch in a method"                       => "def self.mark; if @@ready; %s; end; end; Example.mark",
        "the first value of a parameter"             => "def self.mark(value = begin; %s; end); end; Example.mark",
        "a block in a method"                        => "def self.mark; run { %s }; end; Example.mark",
        "a captured block in a method"               => "def self.mark; capture { %s }; end; Example.mark",
        "a proc in a method"                         => "def self.mark; ->{ %s }; end; Example.mark",
        "a captured block of a class"                => "capture { %s }",
        "a block in a captured block of a class"     => "capture { run { %s } }",
        "a proc of a class"                          => "->{ %s }",
        "a constant"                                 => "MARK = begin; 1; %s; end; MARK",
        "a constant with a type"                     => "MARK : Int32 = begin; 1; %s; 1; end; MARK",
        "a proc in a constant"                       => "MARK = ->{ %s }; MARK",
        "a captured block in a constant with a type" => "MARK : Int32 = begin; capture { %s }; 1; end; MARK",
        "a proc in a class variable's first value"   => "@@call : Proc(Int32) = ->{ %s; 1 }",
        "a macro's output in a method"               => "macro emit; %s; end; def self.mark; emit; end; Example.mark",
        "a macro's output in a block of a class"     => "macro emit; %s; end; capture { emit }",
        "a macro's output in a constant with a type" => "macro emit; %s; 1; end; MARK : Int32 = begin; 1; emit; end; MARK",
        "a macro if in a method"                     => "def self.mark; {% if true %} %s {% end %}; end; Example.mark",
        "a macro for in a proc of a class"           => "->{ {% for name in [1] %} %s {% end %} }",
      }.each do |place, code|
        context "with a group of statements in #{place}" do
          it "marks the one class variable that the group writes" do
            ["begin; @@other; @@flag = 1; end", "(@@other; @@flag = 1)", "begin; 1; @@flag = 1; end", "(1; @@flag = 1)"].each do |group|
              thread_local_class_vars(in_place(code, "@[ThreadLocal]; #{group}")).should eq(["@@flag"])
            end
          end

          it "refuses a group that writes two class variables" do
            ["begin; @@flag = 1; @@other = 2; end", "(@@flag = 1; @@other = 2)"].each do |group|
              expect_error_at_thread_local(in_place(code, "@[ThreadLocal]; #{group}"),
                "@[ThreadLocal] applies to one class variable, but the next statement writes @@flag and @@other: put one annotation directly on each class variable write")
            end
          end

          it "refuses a group that writes no class variable" do
            ["begin; 1; @@other; end", "(1; @@other)"].each do |group|
              expect_error_at_thread_local(in_place(code, "@[ThreadLocal]; #{group}"), THREAD_LOCAL_WITHOUT_WRITE)
            end
          end
        end
      end

      it "refuses a group without a write where the language has no class variables" do
        {
          "fun mark : Int32; %s; end",
          "def capture(&block : -> Int32); block; end; capture { %s }",
          "->{ %s }",
          "MARK : Int32 = begin; 1; %s; end; MARK",
        }.each do |code|
          expect_error_at_thread_local(code.sub("%s", "@[ThreadLocal]; (1; 2)"), THREAD_LOCAL_WITHOUT_WRITE)
          assert_error code.sub("%s", "@[ThreadLocal]; (1; @@flag = 2)"), "can't use class variables at the top level"
        end
      end

      # The rule is about running code of a method, a proc or a constant. In
      # these places an annotation keeps its earlier meaning, group or not: it is
      # about the first statement of the group.
      {
        "a class body"                                => "%s",
        "a branch in a class body"                    => "if true; %s; end",
        "a block in a class body"                     => "run { %s }",
        "a class variable's first value"              => "@@value = begin; 1; %s; 1; end",
        "a class variable's first value, with a type" => "@@value : Int32 = begin; 1; %s; 1; end",
        "an instance variable's first value"          => "@value : Int32 = begin; 1; %s; 1; end; new",
        "a macro's output in a class body"            => "macro emit; %s; end; emit",
      }.each do |place, code|
        it "keeps what ThreadLocal means before a group in #{place}" do
          {
            "(@@flag = 1; @@other = 2)" => ["@@flag"],
            "(@@other; @@flag = 1)"     => [] of String,
            "(@@flag = 1; 1)"           => ["@@flag"],
            "(1; 2)"                    => [] of String,
          }.each do |group, expected|
            thread_local_class_vars(in_place(code, "@[ThreadLocal]; #{group}")).should eq(expected)
          end
        end
      end

      it "takes one ThreadLocal for each of two class variables" do
        vars = semantic(thread_local_example("if @@ready; @[ThreadLocal]; @@flag = 1; @[ThreadLocal]; @@other = 2; end")).program.types["Example"].class_vars
        vars.select { |_, var| var.thread_local? }.keys.should eq(["@@flag", "@@other"])
      end

      context "in a method that is typed several times" do
        it "keeps the group in each typed copy of a generic method" do
          expect_only_flag_thread_local("mark_value(1); mark_value(false)", <<-CRYSTAL)
            def self.mark_value(value)
              @[ThreadLocal]
              (@@other; @@flag = 1)
              @@later = 2
            end
            CRYSTAL
        end

        it "marks the class variable of a generic type" do
          ["Box(Int32).mark(1); Box(String).mark(2)", "Box(String).flag; Box(Int32).mark(1)"].each do |calls|
            result = semantic <<-CRYSTAL
              class Box(T)
                @@flag = 0
                @@other = 0

                def self.mark(value)
                  @[ThreadLocal]
                  @@flag = value if @@other
                end

                def self.flag
                  @@flag
                end
              end
              #{calls}
              CRYSTAL
            vars = result.program.types["Box"].as(Crystal::ClassVarContainer).class_vars
            vars["@@flag"].thread_local?.should be_true
            vars["@@other"].thread_local?.should be_false
          end
        end

        it "gives the same error in every instance of a generic type" do
          ["Box(Int32).mark", "Box(String).mark", "Box(String).new.mark; Box(Int32).new.mark"].each do |calls|
            expect_error_at_thread_local(<<-CRYSTAL, THREAD_LOCAL_WITHOUT_WRITE)
              class Box(T)
                @@flag = 0

                def self.mark
                  @[ThreadLocal]
                  @@flag
                end

                def mark
                  Box(T).mark
                end
              end
              #{calls}
              CRYSTAL
          end
        end

        it "marks the class variable once for a method that yields to several blocks" do
          expect_only_flag_thread_local("run { 1 }; run { 2 }; run { nil }",
            "def self.run(&); @[ThreadLocal]; {% if false %} 1 {% end %}; @@flag = yield; end")
        end

        it "marks a class variable for the types that inherit it, in any order of calls" do
          calls = ["Parent.mark", "Child.flag", "Grandchild.flag"]
          calls.each_permutation(reuse: false) do |ordered_calls|
            result = semantic <<-CRYSTAL
              class Parent
                @@flag = 0
                @@other = 0

                def self.mark
                  @[ThreadLocal]
                  @@flag = 1 if @@other
                end

                def self.flag
                  @@other
                  @@flag
                end
              end
              class Child < Parent; end
              class Grandchild < Child; end
              #{ordered_calls.join("; ")}
              CRYSTAL
            %w(Parent Child Grandchild).each do |name|
              vars = result.program.types[name].as(Crystal::ClassVarContainer).class_vars
              vars["@@flag"].thread_local?.should be_true
              vars["@@other"].thread_local?.should be_false
            end
          end
        end

        it "marks a class variable that a virtual type writes for every type it can be" do
          ["parent.mark; Child.new.flag", "Child.new.flag; parent.mark"].each do |calls|
            result = semantic <<-CRYSTAL
              class Parent
                @@flag = 0

                def mark
                  @[ThreadLocal]
                  @@flag = 1
                end

                def flag
                  @@flag
                end
              end
              class Child < Parent; end
              parent = Child.new || Parent.new
              #{calls}
              CRYSTAL
            %w(Parent Child).each do |name|
              result.program.types[name].as(Crystal::ClassVarContainer).class_vars["@@flag"].thread_local?.should be_true
            end
          end
        end
      end
    end

    context "at the boundary, where the statement writes the class variable" do
      [
        "@@flag = 1",
        "@@flag += 1",
        "{% verbatim do %} @@flag = 1 {% end %}",
        "begin; @@flag = 1; rescue; end",
        "(@@flag ||= 1) rescue 2",
        "@@flag || (@@flag = 1)",
        "value = @@flag = 1",
        "return @@flag = 1",
        "value = setflag",
        "begin; setflag; rescue; end",
        "begin; {% if true %} @@flag = 1 {% end %}; rescue; end",
        "return setflag",
        "setflag_or",
        "value = setflag_or",
        "[setflag_or]",
      ].each do |statement|
        it "applies ThreadLocal to the class variable that `#{statement}` writes" do
          result = semantic <<-CRYSTAL
            require "prelude"

            class Example
              @@flag = 0

              macro setflag
                @@flag = 1
              end

              macro setflag_or
                @@flag ||= 1
              end

              def self.read
                @[ThreadLocal]
                #{statement}
              end
            end
            Example.read
            CRYSTAL
          result.program.types["Example"].as(Crystal::ClassVarContainer).class_vars["@@flag"].thread_local?.should be_true
        end
      end
    end

    context "just past the boundary, with a tag that a class variable refuses" do
      {"value = (@@count = 2)", "@@count = uninitialized Int32"}.each do |statement|
        it "names the rule when a tag of the class is on `#{statement}`" do
          error = expect_raises(Crystal::TypeException) do
            semantic <<-CRYSTAL
              class Example
                annotation Tag; end
                @@count = 1

                def self.read
                  @[Tag]
                  #{statement}
                end
              end
              Example.read
              CRYSTAL
          end
          error.to_s.should contain("class variables can only be annotated with ThreadLocal")
        end
      end
    end
  end

  describe "#type_assign" do
    it "infers the type of a plain local assignment" do
      assert_type("value = 1") { int32 }
    end

    context "at the boundary with a defined annotation" do
      it "preserves inference for the assignment and its next use" do
        assert_type("annotation Tag; end; @[Tag]; value = 1; other = value") { int32 }
      end
    end

    context "just past the boundary with an invalid annotation name" do
      it "rejects an unknown name on a local assignment" do
        expect_raises(Crystal::TypeException, "undefined constant NoSuchAnnotation") do
          semantic "@[NoSuchAnnotation]; value = 1"
        end
      end

      it "rejects an ordinary type on a local assignment" do
        assert_error "@[Int32]; value = 1", "Int32 is not an annotation, it's a struct"
      end

      assert_syntax_error "@[]; value = 1", "expecting token 'CONST', not ']'"
    end
  end
end

describe Crystal::SemanticVisitor do
  describe "#end_visit_any" do
    it "passes a macro annotation to a group" do
      expect_only_flag_thread_local("{% begin %} @[ThreadLocal] {% end %}; (1; @@flag = 1)")
    end

    context "at the boundary" do
      it "passes a verbatim annotation through empty macro output" do
        expect_only_flag_thread_local("{% verbatim do %}@[ThreadLocal]{% end %}; nothing; (@@other; @@flag = 1)")
      end
    end

    context "just past the boundary" do
      it "keeps a verbatim annotation inside its own group" do
        expect_raises(Crystal::TypeException, THREAD_LOCAL_WITHOUT_WRITE) { semantic thread_local_example("(1; {% verbatim do %}@[ThreadLocal]{% end %}); @@flag = 1") }
      end
    end
  end

  describe "#process_annotations" do
    it "keeps the type of a method with a defined annotation" do
      assert_type(%(@[Deprecated("x")]\ndef old; 1; end\nold)) { int32 }
    end

    context "at the boundary, where a later type has the annotation's name" do
      {
        "a lib"       => %(@[Link("m")]\n  lib LibM; end\n\n  class Link; end),
        "a method"    => %(@[Deprecated("x")]\n  def self.old; end\n\n  class Deprecated; end),
        "a constant"  => %(@[Deprecated("x")]\n  OLD = 1\n\n  class Deprecated; end),
        "an include"  => %(module Helper; end\n  @[Deprecated("x")]\n  include Helper\n\n  class Deprecated; end),
        "an extend"   => %(module Helper; end\n  @[Deprecated("x")]\n  extend Helper\n\n  class Deprecated; end),
        "a statement" => %(@[Deprecated("x")]\n  value = 1\n\n  class Deprecated; end),
      }.each do |target, body|
        it "accepts the annotation of #{target} when a later type has the same name" do
          assert_type("module Example\n  #{body}\nend\n1") { int32 }
        end
      end
    end

    context "at the boundary, where the annotation is declared after an include" do
      it "accepts the annotation" do
        assert_type("module Helper; end; @[Tag]; include Helper; annotation Tag; end; 1") { int32 }
      end
    end

    context "at the boundary, where the annotation is written through an alias" do
      {
        "an instance variable"               => %(alias Short = Tag; class Example; @[Short]; @x : Int32 = 1; end; annotation Tag; end; Example.new; 1),
        "an include"                         => %(module Helper; end; alias Short = Tag; class Example; @[Short]; include Helper; end; annotation Tag; end; 1),
        "a statement"                        => %(alias Short = Tag; @[Short]; value = 1; annotation Tag; end; value),
        "a statement, by an aliased module"  => %(alias Short = Later; @[Short::Tag]; value = 1; module Later; annotation Tag; end; end; value),
        "a statement, by a nested alias"     => %(module Later; alias Short = Tag; end; @[Later::Short]; value = 1; module Later; annotation Tag; end; end; value),
        "a statement, by a global path"      => %(alias Short = Tag; @[::Short]; value = 1; annotation Tag; end; value),
        "a statement, after the declaration" => %(annotation Tag; end; alias Short = Tag; @[Short]; value = 1; value),
      }.each do |target, code|
        it "accepts the annotation of #{target}" do
          assert_type(code) { int32 }
        end
      end
    end

    context "just past the boundary, with an unknown annotation" do
      it "rejects an alias to it on a statement" do
        assert_error "alias Short = NoSuchAnnotation; @[Short]; value = 1", "undefined constant NoSuchAnnotation"
      end

      it "rejects it on an include and an extend" do
        {"include", "extend"}.each do |keyword|
          assert_error "module Helper; end; @[NoSuchAnnotation]; #{keyword} Helper", "undefined constant NoSuchAnnotation"
        end
      end

      it "rejects it on a method" do
        expect_raises(Crystal::TypeException, "undefined constant NoSuchAnnotation") do
          semantic "@[NoSuchAnnotation]; def old; end"
        end
      end
    end
  end

  describe "#check_class_var_annotations" do
    it "leaves a class variable without an annotation shared between threads" do
      result = semantic("class Example; @@flag = 0; end; 1")
      result.program.types["Example"].as(Crystal::ClassVarContainer).class_vars["@@flag"].thread_local?.should be_false
    end

    context "at the boundary with ThreadLocal, the only annotation allowed" do
      {"||=", "&&="}.each do |operator|
        it "applies ThreadLocal to the class variable written with `#{operator}`" do
          result = semantic <<-CRYSTAL
            class Example
              @@flag : Int32? = nil

              def self.read
                @[ThreadLocal]
                @@flag #{operator} 1
              end
            end
            Example.read
            CRYSTAL
          result.program.types["Example"].as(Crystal::ClassVarContainer).class_vars["@@flag"].thread_local?.should be_true
        end
      end
    end

    context "just past the boundary with another defined annotation" do
      {"||=", "&&="}.each do |operator|
        it "rejects another defined annotation on the class variable written with `#{operator}`" do
          error = expect_raises(Crystal::TypeException) do
            semantic <<-CRYSTAL
              annotation Tag; end
              class Example
                @@flag : Int32? = nil

                def self.read
                  @[Tag]
                  @@flag #{operator} 1
                end
              end
              Example.read
              CRYSTAL
          end
          error.to_s.should contain("class variables can only be annotated with ThreadLocal")
        end
      end
    end
  end

  describe "#read_annotations" do
    it "keeps the annotation off a class variable in the assigned value" do
      assert_type(<<-CRYSTAL) { int32 }
        annotation Tag; end
        class Example
          @@count = 1

          def self.read
            @[Tag]
            value = @@count
          end
        end
        Example.read
        CRYSTAL
    end

    context "at the boundary with two defined annotations" do
      it "accepts both and leaves the next statement unannotated" do
        assert_type("annotation Tag; end; @[Tag]; @[Tag]; value = 1; other = value") { int32 }
      end
    end

    context "just past the boundary with an unknown first annotation" do
      it "checks the first name before the second" do
        expect_raises(Crystal::TypeException, "undefined constant NoSuchAnnotation") do
          semantic "@[NoSuchAnnotation]; @[Int32]; value = 1"
        end
      end
    end
  end

  describe "#lookup_annotation" do
    it "resolves a qualified annotation" do
      assert_type("module Container; annotation Tag; end; end; @[Container::Tag]; value = 1") { int32 }
    end

    context "at the boundary with a name defined in the method's module" do
      it "resolves a local annotation in the defining scope" do
        assert_type(<<-CRYSTAL) { int32 }
          module Container
            annotation Tag; end

            def self.read
              @[Tag]
              value = 1
              value
            end
          end

          Container.read
          CRYSTAL
      end
    end

    context "just past the boundary with an unknown second annotation" do
      it "reports the unresolved name after resolving the first" do
        expect_raises(Crystal::TypeException, "undefined constant NoSuchAnnotation") do
          semantic <<-CRYSTAL
            module Container
              annotation Tag; end

              def self.read
                @[Tag]
                @[NoSuchAnnotation]
                value = 1
                value
              end
            end

            Container.read
            CRYSTAL
        end
      end
    end
  end
end

describe Crystal::Call do
  describe "#instantiate" do
    it "selects the write inside a called method" do
      expect_only_flag_thread_local("@[ThreadLocal]; (1; setflag)")
    end

    context "at the boundary" do
      it "keeps a guarded write at the end of the selected group" do
        expect_only_flag_thread_local("@[ThreadLocal]; (1; @@flag = 1 if @@ready)")
      end
    end

    context "just past the boundary" do
      it "rejects a group whose only write is in the callee" do
        expect_raises(Crystal::TypeException, THREAD_LOCAL_WITHOUT_WRITE) { semantic thread_local_example("@[ThreadLocal]; (1; writeflag)") }
      end
    end
  end
end

describe Crystal::MetaTypeVar do
  describe "#make_thread_local" do
    it "marks one group target" do
      expect_only_flag_thread_local("@[ThreadLocal]; (@@flag = 1; @@flag = 2)")
    end

    context "at the boundary" do
      it "keeps the mark when a second group selects the same target" do
        expect_only_flag_thread_local("@[ThreadLocal]; (1; @@flag = 1); @[ThreadLocal]; (2; @@flag = 2)")
      end
    end

    context "just past the boundary" do
      it "refuses a second target in the inner group" do
        expect_raises(Crystal::TypeException, "@[ThreadLocal] applies to one class variable, but the next statement writes @@flag and @@other: put one annotation directly on each class variable write") { semantic thread_local_example("@[ThreadLocal]; (@@flag = 1; (1; @@other = 2))") }
      end
    end
  end
end
