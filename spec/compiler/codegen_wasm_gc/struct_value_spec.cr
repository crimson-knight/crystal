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
      def me : Inner
        self
      end
      def bump : Nil
        @x += 1
      end
      def plus(value : Int32) : Int32
        @x + value
      end
    end
    CRYSTAL
end

private def inner_holder : String
  <<-CRYSTAL
    #{mutable_inner}
    class Holder
      def initialize(@inner : Inner)
      end
      def inner : Inner
        @inner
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

  it "captures a copy of an abstract struct at method entry and still writes the receiver" do
    source = <<-'CRYSTAL'
      abstract struct Counter
        def initialize(@count : Int32)
        end
        def reader : Proc(Int32)
          @count = 3
          read = -> { @count }
          @count = 5
          read
        end
        def value : Int32
          @count
        end
      end
      struct A < Counter
      end
      struct B < Counter
      end
      def show(flag : Bool) : Nil
        current : Counter = flag ? A.new(1) : B.new(2)
        previous = current
        puts current.reader.call
        puts current.value
        puts previous.value
      end
      show(true)
      show(false)
      CRYSTAL
    expected = "1\n5\n1\n2\n5\n2\n"
    run_managed_source(source).should eq(expected)
    run_managed_source(source, release: true).should eq(expected)
  end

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

  it "reuses an abstract field for the same layout and switches members on replacement" do
    source = <<-CRYSTAL
      #{abstract_shapes}
      class Canvas
        def initialize(@shape : Shape)
        end
        def shape : Shape
          @shape
        end
        def replace(shape : Shape) : Int32
          @shape = shape
          7
        end
      end
      canvas = Canvas.new(pick(true))
      saved = canvas.shape
      canvas.shape.x = canvas.replace(Square.new(4))
      puts canvas.shape.x
      puts saved.x
      canvas.replace(Circle.new(3))
      puts canvas.shape.x
      canvas.shape.x = canvas.replace(Circle.new(5))
      puts canvas.shape.x
      canvas.replace(saved)
      saved.x = 9
      puts canvas.shape.x
      CRYSTAL
    run_managed_source(source).should eq("7\n1\n30\n70\n1\n")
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
      class MutableBox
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
      change(Holder.new(MutableBox.new(2)))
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

  it "writes through a bare field getter and isolates a local copy" do
    source = <<-CRYSTAL
      #{inner_holder}
      holder = Holder.new(Inner.new(1))
      holder.inner.x = 5
      copy = holder.inner
      copy.x = 6
      puts holder.inner.x
      CRYSTAL
    run_managed_source(source).should eq("5\n")
  end

  it "keeps a getter chain and bare self live but copies through a local or ordinary method" do
    source = <<-CRYSTAL
      #{inner_holder}
      class Holder
        def change : Nil
          inner.me.x = 4
        end
        def through : Inner
          inner
        end
      end
      struct Outer
        def initialize(@holder : Holder)
        end
        def holder : Holder
          @holder
        end
      end
      holder = Holder.new(Inner.new(1))
      holder.change
      puts holder.inner.x
      outer = Outer.new(holder)
      outer.holder.inner.me.bump
      puts holder.inner.x
      copy = outer.holder.inner.me
      copy.x = 7
      holder.through.x = 8
      holder.inner.x += 3
      puts holder.inner.x
      holder.inner.x = holder.inner.x + 3
      puts holder.inner.x
      other = Holder.new(Inner.new(2))
      holder.inner.x = (other.inner.x = 7)
      puts holder.inner.plus(other.inner.plus(1))
      CRYSTAL
    expected = "4\n5\n5\n8\n15\n"
    run_managed_source(source).should eq(expected)
    run_managed_source(source, release: true).should eq(expected)
  end

  it "uses each dispatched getter's own field and detaches the stored result" do
    source = <<-CRYSTAL
      #{inner_holder}
      class Other
        def initialize(@other_inner : Inner)
        end
        def inner : Inner
          @other_inner
        end
      end
      def choose(first : Bool)
        first ? Holder.new(Inner.new(1)) : Other.new(Inner.new(2))
      end
      def change(first : Bool)
        owner = choose(first)
        copy = owner.inner
        owner.inner.bump
        puts owner.inner.x
        puts copy.x
      end
      change(true)
      change(false)
      CRYSTAL
    run_managed_source(source).should eq("2\n1\n3\n2\n")
  end

  it "selects the last place through parentheses, begin, a conditional and short circuiting" do
    source = <<-CRYSTAL
      #{mutable_inner}
      def choose(first : Bool, optional : Inner?)
        left = Inner.new(1)
        right = Inner.new(2)
        (puts 0; left).bump
        (begin
          right.bump
          first ? left : right
        end).x = 5
        copy = first ? left : right
        copy.x = 6
        puts left.x
        puts right.x
        (optional || right).x = 7
        saved = optional || right
        saved.x = 8
        puts optional.x if optional
        puts right.x
      end
      choose(true, Inner.new(4))
      choose(false, nil)
      CRYSTAL
    run_managed_source(source).should eq("0\n5\n3\n7\n3\n0\n2\n5\n7\n")
  end

  it "detaches a concrete arm when the conditional widens it to a union" do
    source = <<-CRYSTAL
      #{abstract_shapes}
      #{mutable_inner}
      def change(first : Bool)
        inner = Inner.new(1)
        square = Square.new(2)
        (first ? inner : square).x = 8
        puts inner.x
        puts square.x
        (first ? inner : Inner.new(3)).x = 9
        puts inner.x
      end
      change(true)
      change(false)
      CRYSTAL
    run_managed_source(source).should eq("1\n2\n9\n1\n2\n1\n")
  end

  it "returns the right-hand place of a local, chained or field assignment" do
    source = <<-CRYSTAL
      #{inner_holder}
      class Holder
        def store(value : Inner) : Nil
          (@inner = value).x = 5
          puts value.x
          puts @inner.x
        end
      end
      original = Inner.new(1)
      (saved = original).x = 5
      puts saved.x
      puts original.x
      (first = second = original).x = 6
      puts original.x
      puts first.x
      puts second.x
      (fresh = Inner.new(7)).x = 8
      puts fresh.x
      Holder.new(Inner.new(1)).store(Inner.new(2))
      CRYSTAL
    expected = "1\n5\n6\n5\n5\n7\n5\n2\n"
    run_managed_source(source).should eq(expected)
    run_managed_source(source, release: true).should eq(expected)
  end

  it "keeps local, captured and nested field receivers live through replacement" do
    source = <<-CRYSTAL
      #{mutable_inner}
      struct Outer
        def initialize(@inner : Inner)
        end
        def inner : Inner
          @inner
        end
      end
      class Container
        def initialize(@outer : Outer)
        end
        def outer : Outer
          @outer
        end
        def replace(value : Inner) : Int32
          @outer = Outer.new(value)
          value.x = 90
          1
        end
      end
      local = Inner.new(1)
      saved = local
      puts local.plus((local = Inner.new(9); 1))
      puts saved.x
      captured = local
      replace = ->{ captured = Inner.new(6); 2 }
      puts captured.plus(replace.call)
      puts captured.x
      puts local.x
      container = Container.new(Outer.new(Inner.new(3)))
      copy = container.outer
      replacement = Inner.new(8)
      puts container.outer.inner.plus(container.replace(replacement))
      puts container.outer.inner.x
      puts replacement.x
      puts copy.inner.x
      CRYSTAL
    expected = "10\n1\n8\n6\n9\n9\n8\n8\n3\n"
    run_managed_source(source).should eq(expected)
    run_managed_source(source, release: true).should eq(expected)
  end

  it "takes method and constructor arguments immediately and block and proc arguments at entry" do
    source = <<-CRYSTAL
      #{inner_holder}
      def show(value : Inner, number : Int32) : Nil
        puts value.x
        value.x = 20
        puts number
      end
      class Pair
        def initialize(@first : Inner, @number : Int32)
        end
        def first : Inner
          @first
        end
      end
      def hand(&) : Nil
        yielded = Inner.new(1)
        yield yielded, (yielded.x = 9)
        puts yielded.x
        yield yielded, (yielded = Inner.new(8); 2)
        puts yielded.x
      end
      holder = Holder.new(Inner.new(1))
      show(holder.inner, (holder.inner.x = 9))
      puts holder.inner.x
      argument = Inner.new(3)
      pair = Pair.new(argument, (argument = Inner.new(4); 2))
      puts pair.first.x
      puts argument.x
      hand { |value, number| puts value.x; value.x = 20; puts number }
      callback = ->(value : Inner, number : Int32) { puts value.x; value.x = 30; puts number }
      callback.call(argument, (argument.x = 9))
      puts argument.x
      callback.call(argument, (argument = Inner.new(4); 2))
      puts argument.x
      CRYSTAL
    expected = "1\n9\n9\n3\n4\n9\n9\n9\n8\n2\n8\n9\n9\n9\n4\n2\n4\n"
    run_managed_source(source).should eq(expected)
    run_managed_source(source, release: true).should eq(expected)
  end

  it "keeps the yield, inline return and block break places until a store" do
    source = <<-CRYSTAL
      #{inner_holder}
      def change(& : -> Inner) : Nil
        (yield).bump
      end
      class Holder
        def choose(&) : Inner
          return @inner if yield
          Inner.new(100)
        end
      end
      holder = Holder.new(Inner.new(1))
      change { holder.inner }
      puts holder.inner.x
      saved = holder.choose { true }
      holder.choose { true }.x = 5
      holder.choose { false }.x = 6
      puts holder.inner.x
      puts saved.x
      holder.choose { break holder.inner }.x = 7
      copy = holder.choose { break holder.inner }
      copy.bump
      puts holder.inner.x
      CRYSTAL
    run_managed_source(source).should eq("2\n5\n2\n7\n")
  end

  it "preserves loop and rescue places as receivers and detaches their stored values" do
    source = <<-CRYSTAL
      #{mutable_inner}
      original = Inner.new(1)
      (while true
        break original
      end).x = 5
      saved = while true
        break original
      end
      saved.bump
      puts original.x
      (begin
        raise "fail"
      rescue
        original
      ensure
        original.x = 7
      end).bump
      puts original.x
      puts saved.x
      CRYSTAL
    run_managed_source(source).should eq("5\n8\n6\n")
  end

  it "sees replacements in ensure and then detaches function results" do
    source = <<-CRYSTAL
      #{mutable_inner}
      def leave(value : Inner) : Inner
        return value
      ensure
        value = Inner.new(70)
      end
      original = Inner.new(1)
      puts leave(original).x
      puts original.x
      saved = begin
        original
      ensure
        original = Inner.new(60)
      end
      puts saved.x
      saved.bump
      puts original.x
      read = ->{
        begin
          original
        ensure
          original.x = 9
        end
      }
      read.call.bump
      puts original.x
      CRYSTAL
    expected = "70\n1\n60\n60\n9\n"
    run_managed_source(source).should eq(expected)
    run_managed_source(source, release: true).should eq(expected)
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

  it "mutates through fallthrough and next block results until they are stored" do
    source = <<-CRYSTAL
      #{mutable_inner}
      def take(&)
        yield
      end
      original = Inner.new(1)
      take { original }.x = 2
      puts original.x
      saved = take { original }
      take { next original }.x = 3
      puts original.x
      puts saved.x
      copy = take { next original }
      copy.bump
      puts original.x
      CRYSTAL
    run_managed_source(source).should eq("2\n3\n2\n3\n")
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

  it "copies the rescue result after ensure changes the original" do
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
    run_managed_source(source).should eq("2\n2\n")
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

  it "copies loop and early return values after cleanup" do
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
    run_managed_source(source).should eq("2\n3\n1\n")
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

describe "WasmGC deferred struct arguments" do
  before_each { require_wasm_gc_tools }

  it "uses the current struct in both a method branch and a proc branch" do
    source = <<-'CRYSTAL'
      struct Reading
        def initialize(@level : Int32)
        end
        def level : Int32
          @level
        end
        def level=(value : Int32) : Int32
          @level = value
        end
      end
      class Reporter
        def call(reading : Reading, later : Int32) : Nil
          puts "method"
          puts reading.level
          reading.level = 40
          puts later
        end
      end

      def check(use_proc : Bool) : Nil
        reading = Reading.new(1)
        receiver = if use_proc
          ->(item : Reading, later : Int32) { puts "proc"; puts item.level; item.level = 30; puts later }
        else
          Reporter.new
        end
        receiver.call(reading, (reading.level = 9))
        puts reading.level
      end

      check(false)
      check(true)
      CRYSTAL
    expected = "method\n9\n9\n9\nproc\n9\n9\n9\n"
    run_managed_source(source).should eq(expected)
    run_managed_source(source, release: true).should eq(expected)
  end

  it "preserves the struct when the next argument replaces the whole value" do
    source = <<-'CRYSTAL'
      struct Tag
        def initialize(@n : Int32)
        end
        def n : Int32
          @n
        end
      end
      def show(x : Tag, y : Int32) : Nil
        puts x.n
      end
      def show(x : Tag, y : String) : Nil
        puts "s"
      end
      x = Tag.new(1)
      show(x, (x = Tag.new(9); "a" == "a" ? 0 : "s"))
      CRYSTAL
    expected = "9\n"
    run_managed_source(source).should eq(expected)
    run_managed_source(source, release: true).should eq(expected)
  end

  it "recovers the receiver after leaving and reentering the same union arm" do
    source = <<-'CRYSTAL'
      struct Tag
        def initialize(@x : Int32)
        end
        def read(y : Int32) : Int32
          @x
        end
      end
      v = "a" == "a" ? Tag.new(1) : 2
      if v.is_a?(Tag)
        puts v.read((v = 8; v = Tag.new(9); 0))
      end
      CRYSTAL
    expected = "9\n"
    run_managed_source(source).should eq(expected)
    run_managed_source(source, release: true).should eq(expected)
  end

  it "keeps the original dispatch selection with a same-layout replacement" do
    source = <<-'CRYSTAL'
      struct Red
        def initialize(@n : Int32)
        end
        def read(i : Int32) : Int32
          @n
        end
      end
      struct Blue
        def initialize(@n : Int32)
        end
        def read(i : Int32) : Int32
          @n + 100
        end
      end
      v = "a" == "a" ? Red.new(1) : Blue.new(2)
      puts v.read((v = Blue.new(8); 0))
      CRYSTAL
    expected = "8\n"
    run_managed_source(source).should eq(expected)
    run_managed_source(source, release: true).should eq(expected)
  end

  it "reads and writes the replacement through the selected scalar layout" do
    source = <<-'CRYSTAL'
      struct North
        def initialize(@height : Int32)
        end
        def read : Int32
          @height
        end
        def move(delta : Int32) : Int32
          @height += delta
          @height + 100
        end
      end
      struct South
        def initialize(@level : Int32)
        end
        def read : Int32
          @level
        end
        def move(delta : Int32) : Int32
          @level -= delta
          raise "moved" if delta == 4
          @level + 200
        end
      end
      point = "a" == "a" ? North.new(1) : South.new(2)
      original = point
      puts point.read
      puts point.move((point = South.new(8); 1))
      puts point.read
      saved = point
      begin
        puts point.move((point = North.new(7); 4))
      rescue error
        puts error.message
      end
      puts point.read
      puts original.read
      puts saved.read
      CRYSTAL
    expected = "1\n109\n9\nmoved\n3\n1\n9\n"
    run_managed_source(source).should eq(expected)
    run_managed_source(source, release: true).should eq(expected)
  end
end

describe "WasmGC abstract sibling storage" do
  before_each { require_wasm_gc_tools }

  it "writes the current field with the earlier method when a getter changes members twice" do
    source = <<-'CRYSTAL'
      abstract struct Reading
        abstract def value : Int32
        abstract def bump(step : Int32) : Int32
      end
      struct Units < Reading
        def initialize(@units : Int32)
        end
        def value : Int32
          @units
        end
        def bump(step : Int32) : Int32
          @units += step
          @units + 100
        end
      end
      struct Tens < Reading
        def initialize(@tens : Int32)
        end
        def value : Int32
          @tens
        end
        def bump(step : Int32) : Int32
          @tens += step * 10
          @tens + 200
        end
      end
      class Gauge
        def initialize(@reading : Reading)
        end
        def reading : Reading
          @reading
        end
        def replace(@reading : Reading) : Int32
          1
        end
      end
      gauge = Gauge.new(Units.new(1))
      original = gauge.reading
      puts original.value
      puts gauge.reading.bump(gauge.replace(Tens.new(8)))
      puts gauge.reading.is_a?(Tens)
      puts gauge.reading.value
      saved = gauge.reading
      puts gauge.reading.bump(gauge.replace(Units.new(7)))
      puts gauge.reading.is_a?(Units)
      puts gauge.reading.value
      puts original.value
      puts saved.value
      CRYSTAL
    expected = "1\n109\ntrue\n9\n217\ntrue\n17\n1\n9\n"
    run_managed_source(source).should eq(expected)
    run_managed_source(source, release: true).should eq(expected)
  end

  it "refuses a write if a fieldless parent has children with different scalar types" do
    source = <<-'CRYSTAL'
      abstract struct Reading
        abstract def bump(step : Int32) : Nil
      end
      struct Signed < Reading
        def initialize(@units : Int32)
        end
        def bump(step : Int32) : Nil
          @units += step
        end
      end
      struct Unsigned < Reading
        def initialize(@units : UInt32)
        end
        def bump(step : Int32) : Nil
          @units += 1_u32
        end
      end
      def check(flag : Bool) : Nil
        current : Reading = flag ? Signed.new(1) : Unsigned.new(2_u32)
        current.bump((current = Unsigned.new(8_u32); 1))
      end
      check(true)
      CRYSTAL
    {false, true}.each do |release|
      error = expect_raises(ManagedCompilationError, /refusal\.cr:20:3/) { compile_refusal(source, release: release) }
      (error.message || "").should contain("wasm32-gc does not support a delayed read")
    end
  end
end
