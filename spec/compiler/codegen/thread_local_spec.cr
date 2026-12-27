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

  # An uppercase class variable is deprecated, and still compiles.
  it "keeps a class variable apart from the constant of the same name (#573)" do
    run(<<-CRYSTAL).to_string.should eq("[1, 2, 0] 3")
    require "prelude"

    class Foo
      X = [1, 2, ARGV.size]
      @[ThreadLocal]
      @@X : Int32 = 3 + ARGV.size

      def self.both : String
        "\#{X} \#{@@X}"
      end
    end

    Foo.both
    CRYSTAL
  end
end
