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

  # The compiler stops with "Module validation failed", with an annotated
  # declaration too: https://github.com/crimson-knight/crystal/issues/543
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
