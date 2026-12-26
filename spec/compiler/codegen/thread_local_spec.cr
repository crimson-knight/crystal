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
