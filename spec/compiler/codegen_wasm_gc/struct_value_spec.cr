require "./spec_helper"

private def mutable_inner : String
  <<-'CRYSTAL'
    struct Inner
      def initialize(@x : Int32)
      end
      def x : Int32
        @x
      end
      def x=(value : Int32) : Int32
        @x = value
      end
    end
    CRYSTAL
end

private def abstract_shapes : String
  <<-'CRYSTAL'
    abstract struct Shape
      abstract def x : Int32
      abstract def x=(value : Int32) : Int32
    end
    struct Square < Shape
      def initialize(@x : Int32)
      end
      def x : Int32
        @x
      end
      def x=(value : Int32) : Int32
        @x = value
      end
    end
    struct Circle < Shape
      def initialize(@radius : Int32)
      end
      def x : Int32
        @radius * 10
      end
      def x=(value : Int32) : Int32
        @radius = value
      end
    end
    def pick(square : Bool) : Shape
      square ? Square.new(1) : Circle.new(2)
    end
    CRYSTAL
end

describe "wasm32-gc struct values" do
  before_each { require_wasm_gc_tools }

  it "copies each concrete layout on assignment through an abstract struct" do
    source = <<-CRYSTAL
      #{abstract_shapes}
      def change(original : Shape)
        copy = original
        copy.x = 7
        puts original.x
        puts copy.x
      end
      change(pick(true))
      change(pick(false))
      CRYSTAL
    expected = "1\n7\n20\n70\n"
    run_managed_source(source).should eq(expected)
    run_managed_source(source, release: true).should eq(expected)
  end

  it "detaches abstract array elements on insertion and retrieval" do
    source = <<-CRYSTAL
      #{abstract_shapes}
      list = Array(Shape).new
      original = pick(true)
      list << original
      list << pick(false)
      original.x = 9
      list[1].x = 6
      puts list[0].x
      puts list[1].x
      CRYSTAL
    run_managed_source(source).should eq("1\n20\n")
  end

  it "copies an abstract field when copying its enclosing struct" do
    source = <<-CRYSTAL
      #{abstract_shapes}
      struct Drawing
        def initialize(@shape : Shape)
        end
        def change
          @shape.x = 8
        end
        def x
          @shape.x
        end
      end
      original = Drawing.new(pick(false))
      copy = original
      copy.change
      puts original.x
      puts copy.x
      CRYSTAL
    run_managed_source(source).should eq("20\n80\n")
  end

  it "yields a separate abstract struct" do
    source = <<-CRYSTAL
      #{abstract_shapes}
      def draw(shape : Shape, &)
        yield shape
        puts shape.x
      end
      draw(pick(true)) { |shape| shape.x = 4; puts shape.x }
      CRYSTAL
    run_managed_source(source).should eq("4\n1\n")
  end

  it "copies a nilable abstract struct and preserves nil" do
    source = <<-CRYSTAL
      #{abstract_shapes}
      def maybe_shape(present : Bool) : Shape?
        pick(false) if present
      end
      def draw(present : Bool)
        original = maybe_shape(present)
        copy = original
        if copy
          copy.x = 7
          puts copy.x
        else
          puts "nil"
        end
        puts original.x if original
      end
      draw(true)
      draw(false)
      CRYSTAL
    run_managed_source(source).should eq("70\n20\nnil\n")
  end

  it "copies a module's struct implementation and shares its class implementation" do
    source = <<-CRYSTAL
      #{mutable_inner}
      module Mutable
        def change
          @x = 7
        end
      end
      struct Inner
        include Mutable
      end
      class Box
        include Mutable
        def initialize(@x : Int32)
        end
        def x
          @x
        end
      end
      struct Holder
        def initialize(@item : Mutable)
        end
        def change
          @item.change
        end
        def x
          @item.x
        end
      end
      def change(original : Holder)
        copy = original
        copy.change
        puts original.x
        puts copy.x
      end
      change(Holder.new(Inner.new(1)))
      change(Holder.new(Box.new(2)))
      CRYSTAL
    run_managed_source(source).should eq("1\n7\n7\n7\n")
  end

  it "captures self on method entry before the method writes a field" do
    source = <<-CRYSTAL
      #{mutable_inner}
      struct Inner
        def reader
          @x = 3
          read = ->{ @x }
          @x = 5
          read
        end
      end
      value = Inner.new(1)
      read = value.reader
      puts read.call
      puts value.x
      CRYSTAL
    run_managed_source(source).should eq("1\n5\n")
  end

  it "keeps a nested struct independent of later receiver writes" do
    source = <<-CRYSTAL
      #{mutable_inner}
      struct Wrap
        def initialize(@inner : Inner)
        end
        def reader
          ->{ @inner.x }
        end
        def change
          @inner.x = 5
        end
      end
      value = Wrap.new(Inner.new(1))
      read = value.reader
      value.change
      puts read.call
      puts value.reader.call
      CRYSTAL
    expected = "1\n5\n"
    run_managed_source(source).should eq(expected)
    run_managed_source(source, release: true).should eq(expected)
  end

  it "shares a mutable self between sibling procs from only one call" do
    source = <<-CRYSTAL
      #{mutable_inner}
      struct Inner
        def counters
          list = Array(Proc(Int32)).new
          list << ->{ @x += 1 }
          list << ->{ @x }
          list
        end
      end
      value = Inner.new(1)
      first = value.counters
      second = value.counters
      puts first[0].call
      puts first[0].call
      puts first[1].call
      puts second[1].call
      puts value.x
      CRYSTAL
    run_managed_source(source).should eq("2\n3\n3\n1\n1\n")
  end

  it "shares captured self with a nested proc" do
    source = <<-CRYSTAL
      #{mutable_inner}
      struct Inner
        def factory
          ->{ ->{ @x += 1 } }
        end
      end
      value = Inner.new(1)
      factory = value.factory
      first = factory.call
      second = factory.call
      puts first.call
      puts second.call
      puts value.x
      CRYSTAL
    run_managed_source(source).should eq("2\n3\n1\n")
  end

  it "captures a fresh self on every entry to an inlined method" do
    source = <<-CRYSTAL
      #{mutable_inner}
      struct Inner
        def each_counter(&)
          @x += 10
          yield ->{ @x += 1 }
        end
      end
      value = Inner.new(1)
      list = Array(Proc(Int32)).new
      while list.size < 2_u32
        value.each_counter { |counter| list << counter }
      end
      puts list[0].call
      puts list[1].call
      puts list[0].call
      puts value.x
      CRYSTAL
    run_managed_source(source).should eq("2\n12\n3\n21\n")
  end

  it "keeps the class receiver shared with its proc" do
    source = <<-'CRYSTAL'
      class Counter
        def initialize(@count : Int32)
        end
        def advance
          @count += 1
        end
        def counter
          ->{ @count += 1 }
        end
      end
      value = Counter.new(1)
      counter = value.counter
      puts value.advance
      puts counter.call
      puts value.advance
      CRYSTAL
    run_managed_source(source).should eq("2\n3\n4\n")
  end

  it "copies the struct inside another struct" do
    source = <<-CRYSTAL
      #{mutable_inner}
      struct Outer
        def initialize(@inner : Inner)
        end
        def bump : Nil
          @inner.x = 9
        end
        def value : Int32
          @inner.x
        end
      end
      a = Outer.new(Inner.new(1))
      b = a
      b.bump
      puts a.value
      puts b.value
      CRYSTAL
    expected = "1\n9\n"
    run_managed_source(source).should eq(expected)
    run_managed_source(source, release: true).should eq(expected)
  end

  it "returns an independent struct from a getter" do
    source = <<-CRYSTAL
      #{mutable_inner}
      class Holder
        def initialize(@inner : Inner)
        end
        def inner : Inner
          @inner
        end
      end
      h = Holder.new(Inner.new(1))
      h.inner.x = 5
      puts h.inner.x
      CRYSTAL
    run_managed_source(source).should eq("1\n")
  end

  it "detaches an element before calling a setter on it" do
    source = <<-CRYSTAL
      #{mutable_inner}
      list = Array(Inner).new
      list << Inner.new(1)
      list[0].x = 5
      puts list[0].x
      CRYSTAL
    run_managed_source(source).should eq("1\n")
  end

  it "copies the active struct of a nilable union" do
    source = <<-CRYSTAL
      #{mutable_inner}
      def pick(flag : Bool) : Inner | Nil
        flag ? Inner.new(1) : nil
      end
      a = pick(true)
      b = a
      if b
        b.x = 7
      end
      if a
        puts a.x
      end
      if b
        puts b.x
      end
      CRYSTAL
    expected = "1\n7\n"
    run_managed_source(source).should eq(expected)
    run_managed_source(source, release: true).should eq(expected)
  end

  it "passes a separate value to a yielded argument" do
    source = <<-CRYSTAL
      #{mutable_inner}
      def each_inner(value : Inner, &)
        yield value
        puts value.x
      end
      each_inner(Inner.new(1)) { |v| v.x = 4; puts v.x }
      CRYSTAL
    run_managed_source(source).should eq("4\n1\n")
  end

  it "passes proc arguments by value and keeps captured variables shared" do
    source = <<-CRYSTAL
      #{mutable_inner}
      s = Inner.new(1)
      f = ->(v : Inner) { v.x = 3; v.x }
      puts f.call(s)
      puts s.x
      t = s
      g = ->{ s.x = 8; s.x }
      puts g.call
      puts s.x
      puts t.x
      CRYSTAL
    run_managed_source(source).should eq("3\n1\n8\n8\n1\n")
  end

  it "mutates self in place and returns a separate value" do
    source = <<-'CRYSTAL'
      struct P
        def initialize(@x : Int32)
        end
        def bump : Nil
          @x += 1
        end
        def bumped : P
          bump
          self
        end
        def x : Int32
          @x
        end
      end
      a = P.new(1)
      b = a.bumped
      b.bump
      puts a.x
      puts b.x
      CRYSTAL
    run_managed_source(source).should eq("2\n3\n")
  end

  it "reads a struct from a scalar union" do
    source = <<-'CRYSTAL'
      struct P
        def initialize(@x : Int32)
        end
        def x : Int32
          @x
        end
        def x=(v : Int32) : Int32
          @x = v
        end
      end
      a : P | Int32 = P.new(1)
      b = a
      if b.is_a?(P)
        puts b.x
      end
      if a.is_a?(P)
        puts a.x
      end
      CRYSTAL
    run_managed_source(source).should eq("1\n1\n")
  end

  it "copies through two nested struct fields" do
    source = <<-CRYSTAL
      #{mutable_inner}
      struct Middle
        def initialize(@inner : Inner)
        end
        def change : Nil
          @inner.x = 8
        end
        def value : Int32
          @inner.x
        end
      end
      struct Outer
        def initialize(@middle : Middle)
        end
        def change : Nil
          @middle.change
        end
        def value : Int32
          @middle.value
        end
      end
      original = Outer.new(Middle.new(Inner.new(1)))
      copy = original
      copy.change
      puts original.value
      puts copy.value
      CRYSTAL
    run_managed_source(source).should eq("1\n8\n")
  end

  it "copies constructor arguments and mutates the stored field in place" do
    source = <<-CRYSTAL
      #{mutable_inner}
      class Holder
        def initialize(@inner : Inner)
        end
        def change : Nil
          @inner.x = 8
        end
        def value : Int32
          @inner.x
        end
      end
      original = Inner.new(1)
      holder = Holder.new(original)
      original.x = 3
      puts holder.value
      holder.change
      puts holder.value
      puts original.x
      CRYSTAL
    run_managed_source(source).should eq("1\n8\n3\n")
  end

  it "isolates both fallthrough and next block results" do
    source = <<-CRYSTAL
      #{mutable_inner}
      def take(&)
        yield
      end
      original = Inner.new(1)
      take { original }.x = 2
      puts original.x
      take { next original }.x = 3
      puts original.x
      CRYSTAL
    run_managed_source(source).should eq("1\n1\n")
  end

  it "detaches the result of a proc from the captured cell" do
    source = <<-CRYSTAL
      #{mutable_inner}
      original = Inner.new(1)
      read = -> { original }
      read.call.x = 2
      puts original.x
      original.x = 3
      puts read.call.x
      CRYSTAL
    expected = "1\n3\n"
    run_managed_source(source).should eq(expected)
    run_managed_source(source, release: true).should eq(expected)
  end

  it "saves a rescue result before ensure changes the original" do
    source = <<-CRYSTAL
      #{mutable_inner}
      original = Inner.new(1)
      result = begin
        raise "fail"
      rescue
        original
      ensure
        original.x = 2
      end
      puts result.x
      result.x = 3
      puts original.x
      CRYSTAL
    run_managed_source(source).should eq("1\n2\n")
  end

  it "yields an independent value on both passes" do
    source = <<-CRYSTAL
      #{mutable_inner}
      def twice(value : Inner, &)
        yield value
        yield value
        puts value.x
      end
      twice(Inner.new(1)) do |item|
        puts item.x
        item.x = 8
      end
      CRYSTAL
    run_managed_source(source).should eq("1\n1\n1\n")
  end

  it "isolates loop and early return values before cleanup" do
    source = <<-CRYSTAL
      #{mutable_inner}
      def select_value(value : Inner) : Inner
        while true
          begin
            break value
          ensure
            value.x = 2
          end
        end
      end
      def read(value : Inner) : Inner
        return value
      ensure
        value.x = 3
      end
      original = Inner.new(1)
      puts select_value(original).x
      puts read(original).x
      puts original.x
      CRYSTAL
    run_managed_source(source).should eq("1\n1\n1\n")
  end

  it "separates chained assignments and keeps the old element across growth" do
    source = <<-CRYSTAL
      #{mutable_inner}
      first = second = Inner.new(1)
      second.x = 4
      puts first.x
      list = Array(Inner).new(1_u8)
      list << first
      first.x = 5
      saved = list[0]
      list << second
      saved.x = 6
      puts list[0].x
      puts list[1].x
      puts saved.x
      CRYSTAL
    run_managed_source(source).should eq("1\n1\n4\n6\n")
  end

  it "copies concrete generic fields and preserves reference identity" do
    source = <<-CRYSTAL
      #{mutable_inner}
      struct Pair(T)
        def initialize(@item : T, @list : Array(Int32))
        end
        def change : Nil
          @item.x = 8
          @list << 2
        end
        def value : Int32
          @item.x
        end
      end
      list = Array(Int32).new
      original = Pair(Inner).new(Inner.new(1), list)
      copy = original
      copy.change
      puts original.value
      puts copy.value
      puts list[0]
      CRYSTAL
    run_managed_source(source).should eq("1\n8\n2\n")
  end

  it "copies only the struct arm of a mixed union" do
    source = <<-CRYSTAL
      #{mutable_inner}
      def choose(index : Int32) : Inner | Int32 | Nil
        return Inner.new(1) if index == 0
        return 42 if index == 1
        nil
      end
      index = 0
      while index < 3
        original = choose(index)
        copy = original
        if copy.is_a?(Inner)
          copy.x = 5
          puts copy.x
        elsif copy.is_a?(Int32)
          puts copy
        else
          puts "nil"
        end
        puts original.x if original.is_a?(Inner)
        index += 1
      end
      CRYSTAL
    run_managed_source(source).should eq("5\n1\n42\nnil\n")
  end
end
