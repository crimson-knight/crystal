require "../../spec_helper"

describe "Code gen: exception" do
  it "codegens rescue specific leaf exception" do
    run(<<-CRYSTAL).to_i.should eq(1)
      require "prelude"

      class Foo < Exception
      end

      def foo
        raise Foo.new
      end

      def bar(x)
        1
      end

      begin
        foo
        2
      rescue ex : Foo
        bar(ex)
      end
      CRYSTAL
  end

  it "codegens exception handler with return" do
    run(<<-CRYSTAL).to_i.should eq(1)
      require "prelude"

      def foo
        begin
          return 1
        ensure
          1 + 2
        end
      end

      foo
      CRYSTAL
  end

  it "does ensure after rescue which returns (#171)" do
    run(<<-CRYSTAL).to_i.should eq(2)
      require "prelude"

      class Global
        @@x = 0

        def self.x=(@@x)
        end

        def self.x
          @@x
        end
      end

      def foo
        raise "foo"
      rescue
        Global.x += 1
        return
      ensure
        Global.x += 1
      end

      foo

      Global.x
      CRYSTAL
  end

  it "executes body if nothing raised (1)" do
    run(<<-CRYSTAL).to_i.should eq(3)
      require "prelude"

      y = 1
      x = begin
            2
          rescue
            y = 10
          end
      x + y
      CRYSTAL
  end

  it "executes rescue if something is raised conditionally" do
    run(<<-CRYSTAL).to_i.should eq(8)
      require "prelude"

      y = 1
      x = 1

      x = begin
            y == 1 ? raise("Oh no!") : nil
            y = 10
          rescue
            y = 4
          end
      x + y
      CRYSTAL
  end

  it "executes rescue if something is raised unconditionally" do
    run(<<-CRYSTAL).to_i.should eq(6)
      require "prelude"

      y = 1
      x = 1
      x = begin
            raise "Oh no!"
            y = 10
          rescue
            y = 3
          end
      x + y
      CRYSTAL
  end

  it "can result into union (1)" do
    run(<<-CRYSTAL).to_i.should eq(1)
      require "prelude"

      x = begin
            1
          rescue
            2.1
          end
      x.to_i
      CRYSTAL
  end

  it "can result into union (2)" do
    run(<<-CRYSTAL).to_i.should eq(2)
      require "prelude"

      y = begin
            1 > 0 ? raise("Oh no!") : 0
          rescue
            2.1
          end
      y.to_i
      CRYSTAL
  end

  it "handles nested exceptions" do
    run(<<-CRYSTAL).to_i.should eq(3)
      require "prelude"

      a = 0
      b = begin
            begin
              raise "Oh no!"
            rescue
              a = 1
              raise "Boom!"
            end
          rescue
            2
          end

      a + b
      CRYSTAL
  end

  it "executes ensure when no exception is raised (1)" do
    run(<<-CRYSTAL).to_i.should eq(10)
      require "prelude"

      a = 0
      b = begin
            a = 1
          rescue
            a = 3
          ensure
            a = 10
          end
      a
      CRYSTAL
  end

  it "executes ensure when no exception is raised (2)" do
    run(<<-CRYSTAL).to_i.should eq(1)
      require "prelude"

      a = 0
      b = begin
            a = 1
          rescue
            a = 3
          ensure
            a = 10
          end
      b
      CRYSTAL
  end

  it "executes ensure when exception is raised (1)" do
    run(<<-CRYSTAL).to_i.should eq(2)
      require "prelude"

      a = 0
      b = begin
            a = 1
            raise "Oh no!"
          rescue
            a = 3
          ensure
            a = 2
          end
      a
      CRYSTAL
  end

  it "executes ensure when exception is raised (2)" do
    run(<<-CRYSTAL).to_i.should eq(3)
      require "prelude"

      a = 0
      b = begin
            a = 1
            raise "Oh no!"
          rescue
            a = 3
          ensure
            a = 2
          end
      b
      CRYSTAL
  end

  it "executes ensure when exception is unhandled (1)" do
    run(<<-CRYSTAL).to_i.should eq(3)
      require "prelude"

      class Ex1 < Exception; end

      a = 0
      b = begin
            begin
              a = 1
              raise "Oh no!"
            rescue Ex1
              a = 2
            ensure
              a = 3
            end
          rescue
            4
          end
      a
      CRYSTAL
  end

  it "executes ensure when exception is unhandled (2)" do
    run(<<-CRYSTAL).to_i.should eq(4)
      require "prelude"

      class Ex1 < Exception; end

      a = 0
      b = begin
            begin
              a = 1
              raise "Oh no!"
            rescue Ex1
              a = 2
            ensure
              a = 3
            end
          rescue
            4
          end
      b
      CRYSTAL
  end

  it "ensure without rescue" do
    run(<<-CRYSTAL).to_i.should eq(1)
      require "prelude"

      a = 0
      begin
        begin
          raise "Oh no!"
        ensure
          a = 1
        end
      rescue
      end

      a
      CRYSTAL
  end

  it "executes ensure when the main block returns" do
    run(<<-CRYSTAL).to_i.should eq(0)
      require "prelude"

      struct Nil; def to_i; 0; end; end

      def foo(x)
        begin
          return 0 if 1 == 1
        ensure
          x.value = 1
        end
      end

      x = 0
      foo(pointerof(x)).to_i
      CRYSTAL
  end

  it "executes ensure when the main block returns" do
    run(<<-CRYSTAL).to_i.should eq(1)
      require "prelude"

      def foo(x)
        begin
          return 0 if 1 == 1
        ensure
          x.value = 1
        end
      end

      x = 0
      foo(pointerof(x))
      x
      CRYSTAL
  end

  it "executes ensure when the main block yields and returns" do
    run(<<-CRYSTAL).to_i.should eq(1)
      require "prelude"

      def foo2(x)
        begin
          yield
        ensure
          x.value = 1
        end
      end

      def bar2(y)
        foo2(y) do
          return if 1 == 1
        end
      end

      x = 0
      bar2(pointerof(x))
      x
      CRYSTAL
  end

  it "rescues with type" do
    run(<<-CRYSTAL).to_i.should eq(2)
      require "prelude"

      class Ex1 < Exception; end
      class Ex2 < Exception; end

      a = begin
            raise Ex2.new
          rescue Ex1
            1
          rescue Ex2
            2
          end

      a
      CRYSTAL
  end

  it "rescues with types defaults to generic rescue" do
    run(<<-CRYSTAL).to_i.should eq(3)
      require "prelude"

      class Ex1 < Exception; end
      class Ex2 < Exception; end

      a = begin
            raise "Oh no!"
          rescue Ex1
            1
          rescue Ex2
            2
          rescue
            3
          end

      a
      CRYSTAL
  end

  it "handles exception in outer block (1)" do
    run(<<-CRYSTAL).to_i.should eq(2)
      require "prelude"

      class Ex1 < Exception; end
      class Ex2 < Exception; end

      p = 0
      x = begin
            begin
              raise Ex1.new
            rescue Ex2
              p = 1
              1
            end
          rescue
            2
          end

      x
      CRYSTAL
  end

  it "handles exception in outer block (2)" do
    run(<<-CRYSTAL).to_i.should eq(0)
      require "prelude"

      class Ex1 < Exception; end
      class Ex2 < Exception; end

      p = 0
      x = begin
            begin
              raise Ex1.new
            rescue Ex2
              p = 1
              1
            end
          rescue
            2
          end

      p
      CRYSTAL
  end

  it "handles subclass" do
    run(<<-CRYSTAL).to_i.should eq(1)
      require "prelude"

      class Ex1 < Exception; end
      class Ex2 < Exception; end
      class Ex3 < Ex1; end

      x = 0
      begin
        raise Ex3.new
      rescue Ex1
        x = 1
      end
      x
      CRYSTAL
  end

  it "handle multiple exception types (1)" do
    run(<<-CRYSTAL).to_i.should eq(1)
      require "prelude"

      class Ex1 < Exception; end
      class Ex2 < Exception; end

      x = 0
      begin
        raise Ex2.new
      rescue Ex1 | Ex2
        x = 1
      end
      x
      CRYSTAL
  end

  it "handle multiple exception types (2)" do
    run(<<-CRYSTAL).to_i.should eq(1)
      require "prelude"

      class Ex1 < Exception; end
      class Ex2 < Exception; end

      x = 0
      begin
        raise Ex1.new
      rescue Ex1 | Ex2
        x = 1
      end
      x
      CRYSTAL
  end

  it "receives exception object" do
    run(<<-CRYSTAL).to_string.should eq("Ex1")
      require "prelude"

      class Ex1 < Exception
        def to_s(io)
          io << "Ex1"
        end
      end

      x = ""
      begin
        raise Ex1.new
      rescue ex
        x = ex.to_s
      end

      x
      CRYSTAL
  end

  it "executes else if no exception is raised (1)" do
    run(<<-CRYSTAL).to_i.should eq(3)
      require "prelude"

      x = 1
      y = begin
          rescue ex
            x = 2
          else
            x = 3
          end
      x
      CRYSTAL
  end

  it "executes else if no exception is raised (2)" do
    run(<<-CRYSTAL).to_i.should eq(3)
      require "prelude"

      x = 1
      y = begin
          rescue ex
            x = 2
          else
            x = 3
          end
      y
      CRYSTAL
  end

  it "doesn't execute else if exception is raised (1)" do
    run(<<-CRYSTAL).to_i.should eq(2)
      require "prelude"

      class Ex1 < Exception; end

      x = 1
      y = begin
            raise Ex1.new
          rescue ex
            x = 2
          else
            x = 3
          end
      x
      CRYSTAL
  end

  it "doesn't execute else if exception is raised (2)" do
    run(<<-CRYSTAL).to_i.should eq(2)
      require "prelude"

      class Ex1 < Exception; end

      x = 1
      y = begin
            raise Ex1.new
          rescue ex
            x = 2
          else
            x = 3
          end
      y
      CRYSTAL
  end

  it "doesn't execute else if exception is raised conditionally (1)" do
    run(<<-CRYSTAL).to_i.should eq(2)
      require "prelude"

      class Ex1 < Exception; end

      x = 1
      y = begin
            raise Ex1.new if 1 == 1
          rescue ex
            x = 2
          else
            x = 3
          end
      x
      CRYSTAL
  end

  it "doesn't execute else if exception is raised conditionally (2)" do
    run(<<-CRYSTAL).to_i.should eq(2)
      require "prelude"

      class Ex1 < Exception; end

      x = 1
      y = begin
            raise Ex1.new if 1 == 1
          rescue ex
            x = 2
          else
            x = 3
          end
      y
      CRYSTAL
  end

  it "handle exception raised by proc literal" do
    run(<<-CRYSTAL).to_i.should eq(1)
      require "prelude"

      x = 0
      f = -> { raise "Foo" if 1 == 1 }
      begin
        f.call
      rescue
        x = 1
      end
      x
      CRYSTAL
  end

  it "codegens issue #118 (1)" do
    codegen(<<-CRYSTAL)
      require "prelude"

      begin
        raise "hey"
        n = 3
      ensure
        p n
      end
      CRYSTAL
  end

  it "codegens issue #118 (2)" do
    codegen(<<-CRYSTAL)
      require "prelude"

      n = nil
      begin
        raise "hey"
        n = 3
      ensure
        p n
      end
      CRYSTAL
  end

  it "captures exception thrown from proc" do
    run(<<-CRYSTAL).to_i.should eq(2)
      require "prelude"

      def foo
        ->{ raise "OH NO" }.call
      end

      a = 1
      begin
        foo
      rescue
        a = 2
      end
      a
      CRYSTAL
  end

  it "uses exception after rescue" do
    run(<<-CRYSTAL).to_string.should eq("OH NO")
      require "prelude"

      begin
        raise "OH NO"
      rescue ex
      end
      ex.not_nil!.message
      CRYSTAL
  end

  it "doesn't codegen duplicated ensure if unreachable (#709)" do
    codegen(<<-CRYSTAL)
      require "prelude"

      class Foo
        def initialize
          exit if 1 == 2
        end
      end

      begin
        begin
          while true
          end
        ensure
          Foo.new.object_id
        end
      ensure
      end
      CRYSTAL
  end

  it "executes ensure when raising inside rescue" do
    run(<<-CRYSTAL).to_i.should eq(2)
      require "prelude"

      a = 1

      begin
        begin
          raise "OH NO"
        rescue
          raise "LALA"
        ensure
          a = 2
        end
      rescue
      end

      a
      CRYSTAL
  end

  it "executes ensure of break inside while inside body" do
    run(<<-CRYSTAL).to_i.should eq(123)
      require "prelude"

      a = 0
      while true
        begin
          break
        ensure
          a = 123
        end
      end
      a
      CRYSTAL
  end

  it "executes ensure of break inside while inside body with nested handlers" do
    run(<<-CRYSTAL).to_i.should eq(1)
      require "prelude"

      a = 0
      b = 0
      begin
        while true
          begin
            break
          ensure
            a += 1
          end
        end
        b = a
      ensure
        a += 1
      end
      b
      CRYSTAL
  end

  it "executes ensure of break inside while inside body with block" do
    run(<<-CRYSTAL).to_i.should eq(0)
      require "prelude"

      class Global
        @@a = 0
        @@b = 0

        def self.a=(@@a)
        end

        def self.a
          @@a
        end

        def self.b=(@@b)
        end

        def self.b
          @@b
        end
      end

      def bar
        begin
          yield
        ensure
          Global.a = 1
        end
      end

      bar do
        while true
          break
        end
        Global.b = Global.a
      end

      Global.b
      CRYSTAL
  end

  it "executes ensure of break inside while inside rescue" do
    run(<<-CRYSTAL).to_i.should eq(123)
      require "prelude"

      a = 0
      while true
        begin
          raise "OH NO"
        rescue
          break
        ensure
          a = 123
        end
      end
      a
      CRYSTAL
  end

  it "executes ensure of break inside while inside else" do
    run(<<-CRYSTAL).to_i.should eq(123)
      require "prelude"

      a = 0
      while true
        begin
        rescue
        else
          break
        ensure
          a = 123
        end
      end
      a
      CRYSTAL
  end

  it "executes ensure of next inside while inside body" do
    run(<<-CRYSTAL).to_i.should eq(123)
      require "prelude"

      a = 0
      continue = true
      while continue
        continue = false
        begin
          next
        ensure
          a = 123
        end
      end
      a
      CRYSTAL
  end

  it "executes return inside rescue, executing ensure" do
    run(<<-CRYSTAL).to_i.should eq(2)
      require "prelude"

      class Global
        @@x = 0

        def self.x=(@@x)
        end

        def self.x
          @@x
        end
      end

      def foo
        begin
          begin
            raise "foo"
          rescue
            Global.x += 1
            return
          end
        ensure
          Global.x += 1
        end
      end

      foo

      Global.x
      CRYSTAL
  end

  it "executes ensure from return until target" do
    run(<<-CRYSTAL).to_i.should eq(1)
      require "prelude"

      def foo
        yield
        return
      end

      a = 0

      begin
        foo {}
      ensure
        a += 1
      end

      a
      CRYSTAL
  end

  it "executes ensure from return until target" do
    run(<<-CRYSTAL).to_i.should eq(2)
      require "prelude"

      class Global
        @@x = 0

        def self.x=(@@x)
        end

        def self.x
          @@x
        end
      end

      def foo
        begin
          yield
        ensure
          Global.x += 1
        end
      end

      def bar
        begin
          foo do
            return
          end
        ensure
          Global.x += 1
        end
      end

      bar

      Global.x
      CRYSTAL
  end

  it "executes ensure of next inside block" do
    run(<<-CRYSTAL).to_i.should eq(1)
      require "prelude"

      def foo
        yield
      end

      a = 0
      b = 0

      begin
        foo do
          begin
            next
          ensure
            a += 1
          end
        end
        b = a
      ensure
        a += 1
      end

      b
      CRYSTAL
  end

  it "executes ensure of next inside block" do
    run(<<-CRYSTAL).to_i.should eq(1)
      require "prelude"

      class Global
        @@a = 0
        @@b = 0

        def self.a=(@@a)
        end

        def self.a
          @@a
        end

        def self.b=(@@b)
        end

        def self.b
          @@b
        end
      end

      def foo
        begin
          yield
          Global.b = Global.a
        ensure
          Global.a += 1
        end
      end

      begin
        foo do
          begin
            next
          ensure
            Global.a += 1
          end
        end
      ensure
        Global.a += 1
      end

      Global.b
      CRYSTAL
  end

  it "executes ensure of break inside block" do
    run(<<-CRYSTAL).to_i.should eq(1)
      require "prelude"

      def foo
        yield
      end

      a = 0
      b = 0

      begin
        foo do
          begin
            break
          ensure
            a += 1
          end
        end
        b = a
      ensure
        a += 1
      end

      b
      CRYSTAL
  end

  it "executes ensure of calling method when doing break inside block (#1233)" do
    run(<<-CRYSTAL).to_i.should eq(123)
      require "prelude"

      class Global
        @@x = 0

        def self.x=(@@x)
        end

        def self.x
          @@x
        end
      end

      def foo
        yield
      ensure
        Global.x = 123
      end

      foo do
        break
      end

      Global.x
      CRYSTAL
  end

  it "propagates raise status (#2074)" do
    run(<<-CRYSTAL).to_i.should eq(2)
      require "prelude"

      class Foo
        @var : Var?

        def method1
          method2
        end

        def method2
          if var = @var
            var.method3
          end
        end

        def var=(@var)
        end
      end

      class Var
        def method3
          raise "OH NO"
        end
      end

      # method1 isn't marked as raise because @var's type isn't known yet
      Foo.new.method1

      foo = Foo.new
      # This causes method2 to recompute, but method1 doesn't get notified
      # that it might now raise
      foo.var = Var.new
      a = 1
      begin
        foo.method1
      rescue ex
        a = 2
      end
      a
      CRYSTAL
  end

  it "doesn't crash on #1988" do
    run(<<-CRYSTAL).to_i.should eq(42)
      require "prelude"

      begin
        x = 42
      rescue
      end

      if x.is_a?(Int32)
        x
      else
        21
      end
      CRYSTAL
  end

  it "runs #2441" do
    run(<<-CRYSTAL).to_string.should eq("foo")
      require "prelude"

      while true
        begin
          raise "foo"
        rescue ex
          break
        end
      end

      ex.not_nil!.message.to_s
      CRYSTAL
  end

  it "can rescue TypeCastError (#2607)" do
    run(<<-CRYSTAL).to_i.should eq(42)
      require "prelude"

      begin
        (1 || "foo").as(String)
        2
      rescue e : TypeCastError
        42
      rescue e : Exception
        0
      end
      CRYSTAL
  end

  it "can use argument in rescue (#2844)" do
    run(<<-CRYSTAL).to_string.should eq("foo")
      require "prelude"

      def foo(exe)
        begin
          raise exe
        rescue exe
          exe
        end
      end

      ex = Exception.new("foo")
      ex = foo(ex)
      ex.message.not_nil!
      CRYSTAL
  end

  it "can use argument in rescue, with a different type (1) (#2844)" do
    run(<<-CRYSTAL).to_string.should eq("foo")
      require "prelude"

      def foo(exe)
        begin
          raise Exception.new("foo") if 1 == 1
          exe
        rescue exe
          exe
        end
      end

      ex = foo(1).as(Exception)
      ex.message.not_nil!
      CRYSTAL
  end

  it "can use argument in rescue, with a different type (2) (#2844)" do
    run(<<-CRYSTAL).to_i.should eq(10)
      require "prelude"

      def foo(exe)
        begin
          raise Exception.new("foo") if 1 == 2
          exe
        rescue exe
          exe
        end
      end

      foo(10).as(Int32)
      CRYSTAL
  end

  it "runs NoReturn ensure (#3082)" do
    run(<<-CRYSTAL).to_i.should eq(123)
      require "prelude"

      begin
        print 1
        raise "OH NO"
        print 0
      rescue
        print 2
      ensure
        print 3
        exit
        print 4
      end
      print 5
      CRYSTAL
  end

  it "catches exception thrown by as inside method (#4030)" do
    run(<<-CRYSTAL).to_string.should eq("good")
      require "prelude"

      def foo
        a = 1 || ""
        a.as(String)
      end

      begin
        foo
        "bad"
      rescue ex : TypeCastError
        "good"
      end
      CRYSTAL
  end

  it "types parenthesized expression (#5511)" do
    run(<<-CRYSTAL).to_string.should eq("foo")
      require "prelude"

      begin
        ((raise "foo").bar).baz
      rescue ex
        ex.message
      end
      CRYSTAL
  end

  it "codegens return from rescue with value" do
    run(<<-CRYSTAL).to_i.should eq(5)
      require "prelude"

      def foo
        begin
          raise "foo"
        rescue
          return 5
        end
      end

      foo
      CRYSTAL
  end

  it "closures rescue variable (#8141)" do
    codegen(<<-CRYSTAL)
      require "prelude"

      def invoke(&block)
        block.call
      end

      ex = nil

      invoke do
        begin
        rescue ex
        end
      end
      CRYSTAL
  end

  it "handles rescuing module type" do
    run(<<-CRYSTAL).to_i.should eq(1)
      require "prelude"

      module Foo; end

      class Ex1 < Exception
        include Foo
      end

      x = 0
      begin
        raise Ex1.new
      rescue Foo
        x = 1
      end
      x
      CRYSTAL
  end

  it "handles rescuing union between module type and class type" do
    run(<<-CRYSTAL).to_i.should eq(1)
      require "prelude"

      module Foo; end

      abstract class BaseError < Exception; end
      class Ex2 < BaseError; end

      class Ex1 < BaseError
        include Foo
      end

      x = 0
      begin
        raise Ex1.new
      rescue Foo | BaseError
        x = 1
      end
      x
      CRYSTAL
  end

  it "handles rescuing union between module types" do
    run(<<-CRYSTAL).to_i.should eq(1)
      require "prelude"

      module Foo; end
      module Bar; end

      class Ex1 < Exception
        include Foo
      end

      class Ex2 < Exception
        include Bar
      end

      x = 0
      begin
        raise Ex1.new
      rescue Foo | Bar
        x = 1
      end
      x
      CRYSTAL
  end

  it "does not rescue just any module" do
    run(<<-CRYSTAL).to_i.should eq(2)
      require "prelude"

      module Foo; end
      module Bar; end

      class Ex < Exception
        include Foo
      end

      x = 0
      begin
        begin
          raise Ex.new("oh no")
        rescue Bar
          x = 1
        end
      rescue ex
        x = 2
      end
      x
      CRYSTAL
  end

  it "rescues a valid union" do
    run(<<-CRYSTAL).to_i.should eq(1)
      require "prelude"

      module Foo; end
      module Bar; end

      class Ex < Exception
        include Foo
      end

      x = 0
      begin
        raise Ex.new("oh no")
      rescue Union(Foo, Bar)
        x = 1
      end
      x
      CRYSTAL
  end

  it "rescues a valid nested union" do
    run(<<-CRYSTAL).to_i.should eq(1)
      require "prelude"

      module Foo; end
      module Bar; end
      module Baz; end

      class Ex < Exception
        include Foo
      end

      x = 0
      begin
        raise Ex.new("oh no")
      rescue Union(Baz, Union(Foo, Bar))
        x = 1
      end
      x
      CRYSTAL
  end

  it "does not rescue just any union" do
    run(<<-CRYSTAL).to_i.should eq(2)
      require "prelude"

      module Foo; end
      module Bar; end
      module Baz; end

      class Ex < Exception
        include Foo
      end

      x = 0
      begin
        raise Ex.new("oh no")
      rescue Union(Bar, Baz)
        x = 1
      rescue
        x = 2
      end
      x
      CRYSTAL
  end

  describe Crystal::CodeGenVisitor do
    describe "#execute_ensures_until" do
      it "runs each nested ensure once when return leaves an else and the inner ensure raises (#119)" do
        run(<<-CRYSTAL).to_string.should eq("inner outer caught")
          require "prelude"

          class Trace
            class_property text : String = ""
          end

          def leave : Nil
            begin
              begin
                1
              rescue
              else
                return
              ensure
                Trace.text += "inner "
                raise "from ensure"
              end
            ensure
              Trace.text += "outer "
            end
          end

          begin
            leave
          rescue
            Trace.text += "caught"
          end
          Trace.text
          CRYSTAL
      end

      context "at the boundary where the ensure finishes normally" do
        it "runs the ensure once and leaves the method (#119)" do
          run(<<-CRYSTAL).to_i.should eq(1)
            require "prelude"

            class Counter
              class_property ensures : Int32 = 0
            end

            def leave : Nil
              begin
                1
              rescue
                Counter.ensures += 10
              else
                return
              ensure
                Counter.ensures += 1
              end
              Counter.ensures += 100
            end

            leave
            Counter.ensures
            CRYSTAL
        end
      end

      context "just past the boundary, where the ensure raises" do
        it "stays out of the rescue of the handler it leaves (#119)" do
          run(<<-CRYSTAL).to_b.should be_false
            require "prelude"

            class Trace
              class_property? own_rescue : Bool = false
            end

            def leave : Nil
              begin
                return
              rescue
                Trace.own_rescue = true
              ensure
                raise "from ensure"
              end
            end

            begin
              leave
            rescue
            end
            Trace.own_rescue?
            CRYSTAL
        end

        {% for exit in %w[return break next] %}
          {% for section in %w[body rescue else] %}
            it "runs a raising ensure once when {{exit.id}} leaves the {{section.id}} (#119)" do
              run(<<-CRYSTAL).to_i.should eq(11)
                require "prelude"

                class Counter
                  class_property ensures : Int32 = 0
                  class_property own_rescues : Int32 = 0
                end

                def leave(section : String) : Nil
                  done = false
                  until done
                    done = true
                    begin
                      {{exit.id}} if section == "body"
                      raise "enter rescue" if section == "rescue"
                    rescue
                      Counter.own_rescues += 1
                      {{exit.id}} if section == "rescue"
                    else
                      {{exit.id}} if section == "else"
                    ensure
                      Counter.ensures += 1
                      raise "from ensure"
                    end
                  end
                end

                caught = 0
                begin
                  leave({{section}})
                rescue error
                  caught = 10 if error.message == "from ensure"
                end
                expected_rescues = {{section}} == "rescue" ? 1 : 0
                Counter.own_rescues == expected_rescues ? caught + Counter.ensures : -1
                CRYSTAL
            end
          {% end %}
        {% end %}
      end
    end
  end

  {% for section in %w[rescue else] %}
    it "gives the ensure the type a variable had when the {{section.id}} raised (#119)" do
      run(<<-CRYSTAL).to_string.should eq("a string")
        require "prelude"

        def boom(raises : Bool) : Nil
          raise "boom" if raises
        end

        def seen_by_ensure(seen : Array(String)) : Nil
          x = 1
          begin
            boom({{section}} == "rescue")
          rescue
            x = "a string"
            boom(true)
            x = 3
          else
            x = "a string"
            boom(true)
            x = 3
          ensure
            seen << x.to_s
          end
        end

        seen = [] of String
        begin
          seen_by_ensure(seen)
        rescue
        end
        seen.join(",")
        CRYSTAL
    end

    it "gives the ensure the type a variable had when the {{section.id}} always raises (#119)" do
      run(<<-CRYSTAL).to_string.should eq("a string")
        require "prelude"

        def seen_by_ensure(seen : Array(String)) : Nil
          x = 1
          begin
            raise "enter rescue" if {{section}} == "rescue"
          rescue
            x = "a string"
            raise "boom"
          else
            x = "a string"
            raise "boom"
          ensure
            seen << x.to_s
          end
        end

        seen = [] of String
        begin
          seen_by_ensure(seen)
        rescue
        end
        seen.join(",")
        CRYSTAL
    end
  {% end %}

  {% for nested in [false, true] %}
    it "gives the ensure the exception a {{ nested ? "nested ".id : "".id }}rescue stored in the variable before raising (#119)" do
      run(<<-CRYSTAL).to_string.should eq("first")
        require "prelude"

        def seen_by_ensure(seen : Array(String)) : Nil
          x = 1
          begin
            raise "first"
          {% if nested %}
            rescue
              begin
                raise "first"
              rescue x
                raise "second"
              end
          {% else %}
            rescue x
              raise "second"
          {% end %}
          ensure
            seen << (x.is_a?(Exception) ? x.message.to_s : "wrong type")
          end
        end

        seen = [] of String
        begin
          seen_by_ensure(seen)
        rescue
        end
        seen.join(",")
        CRYSTAL
    end
  {% end %}

  it "reads a variable as the body left it after a rescue that changes its type and raises (#119)" do
    run(<<-CRYSTAL).to_i.should eq(41)
      require "prelude"

      def value_after(raises : Bool) : Int32
        x = 41
        begin
          raise "enter rescue" if raises
        rescue
          x = "a string"
          raise "boom"
        ensure
          1
        end
        x.is_a?(Int32) ? x : -1
      end

      value_after(false)
      CRYSTAL
  end

  it "reads a tuple after a handler whose rescue and ensure also assign it (#119)" do
    run(<<-CRYSTAL).to_string.should eq("3,7,nil")
      require "prelude"

      def value_after(reassigns : Bool, pair : {Int32, Int32}?) : {Int32, Int32}?
        x = pair
        begin
          1
        rescue
          x = {"a", "b"}
          raise "again"
        ensure
          x = {3, 4} if reassigns
        end
        x
      end

      sums = [value_after(false, {1, 2}), value_after(true, {1, 2}), value_after(false, nil)]
      sums.map { |pair| pair ? (pair[0] + pair[1]).to_s : "nil" }.join(",")
      CRYSTAL
  end
end
