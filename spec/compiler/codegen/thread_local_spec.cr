{% skip_file if flag?(:openbsd) || (flag?(:win32) && flag?(:gnu)) %}

require "../../spec_helper"

describe "Codegen: thread local" do
  it "works with class variables" do
    run(<<-CRYSTAL).to_i.should eq(123)
    require "prelude"

    class Foo
      @[ThreadLocal]
      @@var = 123

      def self.var
        @@var
      end

      def self.var=(@@var)
      end
    end

    Thread.new { Foo.var = 456 }.join

    Foo.var
    CRYSTAL
  end

  it "isolates a guarded class variable write between threads (#534)" do
    run(<<-CRYSTAL).to_i.should eq(123)
    require "prelude"

    class Example
      @@ready = true
      @@flag = 0

      def self.mark(value : Int32)
        @[ThreadLocal]
        @@flag = value if @@ready
        @@flag
      end

      def self.flag
        @@flag
      end
    end

    Example.mark(123)
    worker = 0
    Thread.new { worker = Example.mark(456) }.join
    worker == 456 ? Example.flag : 0
    CRYSTAL
  end

  it "isolates a class variable write after macro code that expands to nothing (#534)" do
    run(<<-CRYSTAL).to_i.should eq(123)
    require "prelude"

    class Example
      @@flag = 0

      def self.mark(value : Int32)
        @[ThreadLocal]
        {% if flag?(:missing_flag) %}
          puts "mark"
        {% end %}
        @@flag = value
        @@flag
      end

      def self.flag
        @@flag
      end
    end

    Example.mark(123)
    worker = 0
    Thread.new { worker = Example.mark(456) }.join
    worker == 456 ? Example.flag : 0
    CRYSTAL
  end

  it "isolates an inherited class variable that is used before its parent marks it (#534)" do
    run(<<-CRYSTAL).to_i.should eq(123)
    require "prelude"

    class Parent
      @@flag = 0

      def self.flag
        @@flag
      end

      def self.store(value : Int32)
        @@flag = value
      end

      def self.mark(value : Int32)
        @[ThreadLocal]
        @@flag = value
      end
    end

    class Child < Parent
    end

    Child.store(123)
    Parent.mark(1)
    worker = 0
    Thread.new { Child.store(456); worker = Child.flag }.join
    worker == 456 ? Child.flag : 0
    CRYSTAL
  end

  # The compiler refuses this, with an annotated declaration too (see the
  # examples below): https://github.com/crimson-knight/crystal/issues/543
  pending "isolates a class variable that one call reaches in a parent and a child (#543)" do
    run(<<-CRYSTAL).to_i.should eq(1)
    require "prelude"

    class Parent
      @@flag = 0

      def flag
        @@flag
      end

      def mark(value : Int32)
        @[ThreadLocal]
        @@flag = value
      end
    end

    class Child < Parent
    end

    list_of_examples = [Parent.new, Child.new]
    list_of_examples.each &.mark(1)
    Thread.new { list_of_examples.each &.mark(2) }.join
    list_of_examples.sum(&.flag) == 2 ? 1 : 0
    CRYSTAL
  end

  context "with a class variable that one call reaches in a parent and a child (#543)" do
    {
      "an instance method that reads it"       => {"def flag; @@flag; end", "list_of_examples.each &.flag"},
      "an instance method that writes it"      => {"def flag; @@flag = 2; end", "list_of_examples.each &.flag"},
      "an instance method that points to it"   => {"def flag; pointerof(@@flag); end", "list_of_examples.each &.flag"},
      "a class method that reads it"           => {"def self.flag; @@flag; end", "list_of_examples.each &.class.flag"},
      "a class method that writes it"          => {"def self.flag; @@flag = 2; end", "list_of_examples.each &.class.flag"},
      "a method and only the child is marked"  => {"def flag; @@flag; end", "Child.mark; list_of_examples.each &.flag"},
      "a method and only the parent is marked" => {"def flag; @@flag; end", "list_of_examples.each &.flag; Parent.mark"},
    }.each do |title, (method, calls)|
      it "names the class variable and its place for #{title}" do
        code = <<-CRYSTAL
          require "prelude"

          class Parent
            #{title.ends_with?("marked") ? "" : "@[ThreadLocal]"}
            @@flag = 0

            #{method}

            def self.mark
              @[ThreadLocal]
              @@flag = 1
            end
          end

          class Child < Parent
          end

          list_of_examples = [Parent.new, Child.new]
          #{calls}
          CRYSTAL
        error = expect_raises(Crystal::TypeException) { codegen(code) }
        error.message.should eq("thread local class variable @@flag can't be reached by one call on Parent and its subclasses yet: call each class on its own")
        {error.line_number, error.column_number}.should eq({7, method.index!("@@flag") + 3})
      end
    end

    it "accepts a call on each class" do
      run(<<-CRYSTAL).to_i.should eq(12)
        require "prelude"

        class Parent
          @[ThreadLocal]
          @@flag = 0

          def self.flag=(@@flag)
          end

          def self.flag
            @@flag
          end
        end

        class Child < Parent
        end

        Parent.flag = 10
        Child.flag = 2
        Parent.flag &+ Child.flag
        CRYSTAL
    end

    it "accepts one call when the first value needs code, which is read through a function" do
      run(<<-CRYSTAL).to_i.should eq(12)
        require "prelude"

        class Parent
          def flag
            @@flag
          end

          def flag=(@@flag)
          end
        end

        class Child < Parent
        end

        list_of_examples = [Parent.new, Child.new]
        list_of_examples[0].flag = [10]
        list_of_examples[1].flag = [2]

        class Parent
          @[ThreadLocal]
          @@flag : Array(Int32) = [1, 2, 3]
        end

        list_of_examples.sum(&.flag.sum)
        CRYSTAL
    end
  end

  it "works with class variable in main thread" do
    run(<<-CRYSTAL).to_i.should eq(123)
    require "prelude"

    class Foo
      @[ThreadLocal]
      @@a = 123

      def self.a
        @@a
      end
    end

    Foo.a
    CRYSTAL
  end

  it "compiles with class variable referenced from initializer" do
    run(<<-CRYSTAL)
    require "prelude"

    class Foo
      @[ThreadLocal]
      @@x : Foo?
      @@x = nil

      def self.x
        @@x ||= new
      end

      def initialize
        Foo.x
      end
    end

    0
    CRYSTAL
  end
end
