require "../../spec_helper"

# Typed defs that differ only in interchangeable classes share one LLVM
# function (see `Crystal::OwnerShapeSharing`). Each example checks which defs
# share a function and that the program still computes the right value.

private def analyze_shapes(code : String) : Crystal::OwnerShapeSharing
  result = semantic(code, inject_primitives: true)
  sharing = Crystal::OwnerShapeSharing.new(result.program)
  sharing.analyze(result.node)
  sharing
end

# The owner of the def whose function is generated for `owner#name`.
private def function_owner(sharing : Crystal::OwnerShapeSharing, owner : String, name : String) : String
  shape = sharing.shapes.find { |candidate| candidate.typed_def.name == name && candidate.typed_def.owner.to_s == owner }
  shape = shape.should_not be_nil
  (sharing.representative?(shape.typed_def) || shape.typed_def).owner.to_s
end

private def generated_functions(code : String, share : Bool) : Int32
  result = semantic(code, inject_primitives: true)
  result.program.share_owner_shapes = share
  visitor = Crystal::CodeGenVisitor.new(result.program, result.node, single_module: true, debug: Crystal::Debug::None)
  visitor.accept result.node
  visitor.process_finished_hooks
  visitor.finish
  visitor.generated_fun_count
end

# How many typed copies of `owner#name` take one of the given types as their
# last argument, and how many of them use the function of another copy.
private def copies_and_shared(sharing : Crystal::OwnerShapeSharing, owner : String, name : String, list_of_value_types : Array(String)) : {Int32, Int32}
  list_of_copies = sharing.shapes.select do |shape|
    typed_def = shape.typed_def
    typed_def.name == name && typed_def.owner.to_s == owner && list_of_value_types.includes?(typed_def.args.last.type.to_s)
  end
  {list_of_copies.size, list_of_copies.count { |shape| sharing.representative?(shape.typed_def) }}
end

# Types for the examples of issue #580. `Sound` is a mixed union: the classes
# `First`, `Second` and `Fourth` and the struct `Third` include it. So are
# `Tone(Int32)`, `Inner` (included through `Outer`) and `Base | Int32`.
# `Voice` is included by classes only, so a `Voice` is a plain object pointer.
# `describe` prints each element as `number:class`.
private POINTER_WRITE_TYPES = <<-'CRYSTAL'
  require "prelude"

  module Sound
  end

  class First
    include Sound

    def number : Int32
      1
    end
  end

  class Second
    include Sound

    def number : Int32
      2
    end
  end

  struct Third
    include Sound

    def number : Int32
      3
    end
  end

  class Fourth
    include Sound

    def number : Int32
      4
    end
  end

  class Crate(T)
    include Sound

    def number : Int32
      9
    end
  end

  module Tone(T)
  end

  class High
    include Tone(Int32)

    def number : Int32
      5
    end
  end

  class Low
    include Tone(Int32)

    def number : Int32
      6
    end
  end

  struct Flat
    include Tone(Int32)

    def number : Int32
      7
    end
  end

  module Inner
  end

  module Outer
    include Inner
  end

  class Near
    include Outer

    def number : Int32
      11
    end
  end

  class Far
    include Outer

    def number : Int32
      12
    end
  end

  struct Here
    include Outer

    def number : Int32
      13
    end
  end

  abstract class Base
  end

  class Left < Base
    def number : Int32
      21
    end
  end

  class Right < Base
    def number : Int32
      22
    end
  end

  module Voice
  end

  class Loud
    include Voice

    def number : Int32
      31
    end
  end

  class Quiet
    include Voice

    def number : Int32
      32
    end
  end

  struct Int32
    def number : Int32
      self
    end
  end

  struct Nil
    def number : Int32
      0
    end
  end

  class Keeper
    property sound : Sound

    def initialize(@sound : Sound)
    end
  end

  struct KeeperStruct
    getter sound : Sound

    def initialize(@sound : Sound)
    end
  end

  def put(place, value)
    place.value = value
  end

  def describe(list) : String
    list.map { |sound| "#{sound.number}:#{sound.class}" }.join(" ")
  end

  CRYSTAL

# Types for the examples that store values which are no classes themselves but
# name one. `Slot` is a mixed union: `Pointer`, `Int32`, `Proc`, a generic
# struct and the classes `Member`, `Guest` and `Holder(T)` include it. `First`,
# `Second` and `Crate(T)` do not, so a store of a pointer to one of them is
# only seen when the walk notes the pointer type itself.
# `Printed` is included in `Value`. `types_of` prints the type of each element.
private VALUE_KIND_TYPES = <<-'CRYSTAL'
  require "prelude"

  module Slot
  end

  module Printed
  end

  module Ported(T)
  end

  struct Value
    include Printed
  end

  struct Pointer(T)
    include Slot
    include Ported(Int32)
  end

  struct Int32
    include Slot
    include Ported(Int32)
  end

  struct Proc
    include Slot
  end

  class First
  end

  class Second
  end

  class Crate(T)
  end

  class Member
    include Slot
  end

  class Guest
    include Slot
  end

  class Holder(T)
    include Slot
  end

  class SmallHolder(T) < Holder(T)
  end

  struct Wrapped(T)
    include Slot

    def initialize(@content : T)
    end
  end

  class Keeper
    property slot : Slot

    def initialize(@slot : Slot)
    end
  end

  struct KeeperStruct
    getter slot : Slot

    def initialize(@slot : Slot)
    end
  end

  class ClassSide
    class_property slot : Slot = 0
  end

  def types_of(list) : String
    list.map { |value| value.class.to_s }.join(" ")
  end

  first = Pointer(First).new(8_u64)
  second = Pointer(Second).new(8_u64)

  CRYSTAL

# Runs *body* after `VALUE_KIND_TYPES` and returns what it evaluates to.
private def run_value_kind_program(body : String) : String
  run(VALUE_KIND_TYPES + body).to_string
end

# Runs *body* after `POINTER_WRITE_TYPES` and returns what it evaluates to.
private def run_pointer_write_program(body : String) : String
  run(POINTER_WRITE_TYPES + body).to_string
end

describe "Code gen: owner shape sharing" do
  it "shares a def that reads and writes instance variables at equal offsets" do
    code = %(
      class Base
        def initialize(@count : Int32, @step : Int32)
        end

        def advance
          @count = @count &+ @step
          @count &* 2
        end
      end

      class First < Base
      end

      class Second < Base
      end

      first = First.new(1, 10)
      second = Second.new(2, 100)
      first.advance &+ second.advance &+ first.advance
      )
    sharing = analyze_shapes(code)
    function_owner(sharing, "First", "advance").should eq("First")
    function_owner(sharing, "Second", "advance").should eq("First")
    run(code).to_i.should eq(22 + 204 + 42)
  end

  it "keeps apart defs whose instance variables sit at different offsets" do
    code = %(
      class First
        def initialize(@count : Int32, @wide : Int64)
        end

        def advance
          @count = @count &+ 1
          @count &* 2
        end
      end

      class Second
        def initialize(@wide : Int64, @count : Int32)
        end

        def advance
          @count = @count &+ 1
          @count &* 2
        end
      end

      First.new(1, 7_i64).advance &+ Second.new(9_i64, 20).advance
      )
    sharing = analyze_shapes(code)
    function_owner(sharing, "Second", "advance").should eq("Second")
    run(code).to_i.should eq(4 + 42)
  end

  it "shares a def that passes self along to shared defs" do
    code = %(
      class Base
        def initialize(@count : Int32)
        end

        def count_plus(amount : Int32)
          @count &+ amount
        end

        def doubled
          count_plus(1) &* 2
        end

        def total
          doubled &+ helper(self)
        end
      end

      def helper(value : Base)
        value.count_plus(1000)
      end

      class First < Base
      end

      class Second < Base
      end

      First.new(1).total &+ Second.new(20).total
      )
    sharing = analyze_shapes(code)
    function_owner(sharing, "Second", "count_plus").should eq("First")
    function_owner(sharing, "Second", "doubled").should eq("First")
    function_owner(sharing, "Second", "total").should eq("First")
    run(code).to_i.should eq(4 + 1001 + 42 + 1020)
  end

  it "keeps apart defs that call a method each class overrides, and dispatches on self" do
    code = %(
      abstract class Base
        def initialize(@count : Int32)
        end

        abstract def weight : Int32

        def weighted
          work = @count &* weight
          work &+ 1
        end

        def plain
          work = @count &+ 5
          work &* 3
        end
      end

      class First < Base
        def weight : Int32
          work = 10
          work &+ @count
        end
      end

      class Second < Base
        def weight : Int32
          work = 100
          work &+ @count
        end
      end

      def measure(value : Base)
        value.weighted &+ value.plain
      end

      measure(First.new(1)) &+ measure(Second.new(2))
      )
    sharing = analyze_shapes(code)
    function_owner(sharing, "Second", "weighted").should eq("Second")
    function_owner(sharing, "Second", "plain").should eq("First")
    run(code).to_i.should eq(11 + 1 + 18 + 204 + 1 + 21)
  end

  it "shares class methods that do not read the class, and keeps apart those that do" do
    code = %(
      class Base
        def self.scale(value : Int32)
          work = value &* 3
          work &+ 1
        end

        def self.tag_id
          work = crystal_instance_type_id
          work &+ 0
        end

        def initialize(@count : Int32)
        end

        def scaled
          self.class.scale(@count) &+ 7
        end

        def tagged
          self.class.tag_id &+ @count
        end
      end

      class First < Base
      end

      class Second < Base
      end

      first = First.new(1)
      second = Second.new(2)
      same = first.tagged &- 1 == First.crystal_instance_type_id && second.tagged &- 2 == Second.crystal_instance_type_id
      different = first.tagged &- 1 != second.tagged &- 2
      (same && different ? 1000 : 0) &+ first.scaled &+ second.scaled &+ First.scale(5) &+ Second.scale(6)
      )
    sharing = analyze_shapes(code)
    function_owner(sharing, "Second.class", "scale").should eq("First.class")
    function_owner(sharing, "Second", "scaled").should eq("First")
    function_owner(sharing, "Second.class", "tag_id").should eq("Second.class")
    function_owner(sharing, "Second", "tagged").should eq("Second")
    run(code).to_i.should eq(1000 + 11 + 14 + 16 + 19)
  end

  it "shares defs of generic classes instantiated with interchangeable classes" do
    code = %(
      class Item
        def initialize(@count : Int32)
        end

        def count
          @count
        end
      end

      class First < Item
      end

      class Second < Item
      end

      class Box(T)
        def initialize(@item : T, @extra : Int32)
        end

        def total
          work = @item.count &+ @extra
          work &* 2
        end

        def swap(other : T)
          previous = @item
          @item = other
          previous
        end
      end

      first_box = Box(First).new(First.new(1), 10)
      second_box = Box(Second).new(Second.new(2), 100)
      old = second_box.swap(Second.new(3))
      older = first_box.swap(First.new(4))
      first_box.total &+ second_box.total &+ old.count &+ older.count
      )
    sharing = analyze_shapes(code)
    function_owner(sharing, "Box(Second)", "total").should eq("Box(First)")
    function_owner(sharing, "Box(Second)", "swap").should eq("Box(First)")
    run(code).to_i.should eq(28 + 206 + 2 + 1)
  end

  it "shares a def that passes a block to a yielding def" do
    code = %(
      class Base
        def initialize(@count : Int32)
        end

        def each_step(&)
          yield @count
          yield @count &+ 1
        end

        def sum(extra : Int32)
          total = extra
          each_step { |step| total = total &+ step }
          total
        end
      end

      class First < Base
      end

      class Second < Base
      end

      First.new(1).sum(100) &+ Second.new(10).sum(1000)
      )
    sharing = analyze_shapes(code)
    function_owner(sharing, "Second", "sum").should eq("First")
    run(code).to_i.should eq(103 + 1021)
  end

  it "keeps apart defs that store self in a mixed union" do
    code = %(
      class Base
        def initialize(@count : Int32)
        end

        def count
          @count
        end

        def self_or_number(number : Bool)
          number ? 5 : self
        end
      end

      class First < Base
      end

      class Second < Base
      end

      def weigh(value : First | Int32)
        value.is_a?(First) ? value.count : -1
      end

      def weigh(value : Second | Int32)
        value.is_a?(Second) ? value.count &* 10 : -2
      end

      weigh(First.new(3).self_or_number(false)) &+ weigh(Second.new(4).self_or_number(false)) &+ weigh(Second.new(4).self_or_number(true))
      )
    sharing = analyze_shapes(code)
    function_owner(sharing, "Second", "self_or_number").should eq("Second")
    run(code).to_i.should eq(3 + 40 - 1)
  end

  it "keeps apart defs that test or name the class of self" do
    code = %(
      class Base
        def initialize(@count : Int32)
        end

        def matches?(other : Base)
          found = other.is_a?(self)
          found ? @count : 0
        end

        def type_number
          work = self.class.crystal_instance_type_id
          work &+ 0
        end
      end

      class First < Base
      end

      class Second < Base
      end

      class Holder
        def initialize(@held : Base)
        end

        def held
          @held
        end
      end

      first = First.new(1)
      second = Second.new(20)
      ids = first.type_number != second.type_number ? 1000 : 0
      holds_first = Holder.new(first)
      holds_second = Holder.new(second)
      ids &+ first.matches?(holds_first.held) &+ first.matches?(holds_second.held) &+ second.matches?(holds_second.held) &+ second.matches?(holds_first.held)
      )
    sharing = analyze_shapes(code)
    function_owner(sharing, "Second", "matches?").should eq("Second")
    function_owner(sharing, "Second", "type_number").should eq("Second")
    run(code).to_i.should eq(1000 + 1 + 0 + 20 + 0)
  end

  it "keeps apart defs that allocate their class" do
    code = %(
      class Base
        def initialize(@count : Int32)
        end

        def count
          @count
        end

        def copy_plus(amount : Int32)
          self.class.new(@count &+ amount)
        end
      end

      class First < Base
        def count
          @count &* 2
        end
      end

      class Second < Base
        def count
          @count &* 3
        end
      end

      First.new(1).copy_plus(10).count &+ Second.new(2).copy_plus(20).count
      )
    sharing = analyze_shapes(code)
    function_owner(sharing, "Second", "copy_plus").should eq("Second")
    run(code).to_i.should eq(22 + 66)
  end

  it "shares defs that hold another interchangeable class in a nilable instance variable" do
    code = %(
      class Node
        def initialize(@count : Int32)
        end

        def count
          @count
        end
      end

      class FirstNode < Node
      end

      class SecondNode < Node
      end

      class FirstHolder
        @node : FirstNode?

        def node=(@node : FirstNode?)
        end

        def node_count
          node = @node
          node ? node.count &+ 1 : -1
        end
      end

      class SecondHolder
        @node : SecondNode?

        def node=(@node : SecondNode?)
        end

        def node_count
          node = @node
          node ? node.count &+ 1 : -1
        end
      end

      first = FirstHolder.new
      second = SecondHolder.new
      empty = second.node_count
      first.node = FirstNode.new(5)
      second.node = SecondNode.new(50)
      first.node_count &+ second.node_count &+ empty
      )
    sharing = analyze_shapes(code)
    function_owner(sharing, "SecondHolder", "node_count").should eq("FirstHolder")
    run(code).to_i.should eq(6 + 51 - 1)
  end

  it "generates fewer functions, and the same number with sharing off" do
    code = %(
      class Base
        def initialize(@count : Int32)
        end

        def advance(step : Int32)
          @count = @count &+ step
          @count &* 2
        end
      end

      class First < Base
      end

      class Second < Base
      end

      class Third < Base
      end

      First.new(1).advance(1) &+ Second.new(2).advance(2) &+ Third.new(3).advance(3)
      )
    shared = generated_functions(code, share: true)
    separate = generated_functions(code, share: false)
    # `initialize` and `advance` of the second and third class.
    (separate - shared).should eq(4)
  end

  it "runs a program with the prelude, strings and exceptions" do
    run(%(
      require "prelude"

      abstract class Record
        getter name : String
        getter errors = [] of String

        def initialize(@name : String, @age : Int32)
        end

        def describe : String
          "\#{@name} (\#{@age})"
        end

        def validate : Bool
          errors << "\#{self.class.name}: name is empty" if @name.empty?
          errors << "age" if @age < 0
          errors.empty?
        end

        def check!
          raise ArgumentError.new(errors.join(", ")) unless validate
          self
        end
      end

      class Person < Record
      end

      class Animal < Record
      end

      output = [] of String
      list = [Person.new("Ada", 36), Animal.new("Rex", 4), Person.new("", 1), Animal.new("", -1)] of Record
      list.each do |record|
        begin
          output << record.check!.describe
        rescue error : ArgumentError
          output << (error.message || "")
        end
      end
      output.join("; ")
      )).to_string.should eq("Ada (36); Rex (4); Person: name is empty; Animal: name is empty, age")
  end
  # A write through a pointer stores the type id of the value when the element
  # type is a mixed union, and no node of the writing def has that type
  # (issue #580).
  {
    "a module of classes and a struct" => "Sound",
    "a base class and a number"        => "Base | Int32",
    "a nilable module"                 => "Sound | Nil",
  }.each do |label, element|
    it "keeps apart defs that write different classes through a pointer to #{label}" do
      code = %(
        module Sound
        end

        abstract class Base
          include Sound
        end

        class First < Base
          def number
            1
          end
        end

        class Second < Base
          def number
            2
          end
        end

        struct Third
          include Sound

          def number
            3
          end
        end

        struct Int32
          def number
            self
          end
        end

        struct Nil
          def number
            0
          end
        end

        def put(place, value)
          place.value = value
        end

        place = Pointer(#{element}).malloc(1_u64)
        put(place, First.new)
        first = place.value.number
        put(place, Second.new)
        first &* 10 &+ place.value.number
        )
      sharing = analyze_shapes(code)
      list_of_puts = sharing.shapes.select { |shape| shape.typed_def.name == "put" }
      list_of_puts.size.should eq(2)
      list_of_puts.each { |shape| sharing.representative?(shape.typed_def).should be_nil }
      run(code).to_i.should eq(12)
    end
  end

  it "shares defs that write different classes through a pointer to their base class" do
    code = %(
      abstract class Base
      end

      class First < Base
        def number
          1
        end
      end

      class Second < Base
        def number
          2
        end
      end

      def put(place, value)
        place.value = value
      end

      place = Pointer(Base).malloc(1_u64)
      put(place, First.new)
      first = place.value.number
      put(place, Second.new)
      first &* 10 &+ place.value.number
      )
    sharing = analyze_shapes(code)
    list_of_puts = sharing.shapes.select { |shape| shape.typed_def.name == "put" }
    list_of_puts.count { |shape| sharing.representative?(shape.typed_def) }.should eq(1)
    run(code).to_i.should eq(12)
  end

  # Issue #580: each program stores objects of two or more interchangeable
  # classes into one mixed union element type through a pointer. Before the
  # repair the copies of the storing def shared one function, and every
  # element came back with the class of the first one stored.
  {
    "an array literal of two classes and a struct" => {
      "describe([First.new, Second.new, Third.new] of Sound)",
      "1:First 2:Second 3:Third",
    },
    "an array literal of three classes and a struct" => {
      "describe([First.new, Second.new, Fourth.new, Third.new] of Sound)",
      "1:First 2:Second 4:Fourth 3:Third",
    },
    "an array literal with the struct listed first" => {
      "describe([Third.new, First.new, Second.new] of Sound)",
      "3:Third 1:First 2:Second",
    },
    "an array literal with the struct listed between the classes" => {
      "describe([Second.new, Third.new, First.new] of Sound)",
      "2:Second 3:Third 1:First",
    },
    "an array of a base class or a number" => {
      "describe([Left.new, Right.new, 7] of Base | Int32)",
      "21:Left 22:Right 7:Int32",
    },
    "an array of a module or a number" => {
      "describe([First.new, Second.new, Third.new, 7] of Sound | Int32)",
      "1:First 2:Second 3:Third 7:Int32",
    },
    "an array of a nilable module" => {
      "describe([First.new, Second.new, Third.new, nil] of Sound?)",
      "1:First 2:Second 3:Third 0:Nil",
    },
    "an array of a generic module" => {
      "describe([High.new, Low.new, Flat.new] of Tone(Int32))",
      "5:High 6:Low 7:Flat",
    },
    "an array of a module included through another module" => {
      "describe([Near.new, Far.new, Here.new] of Inner)",
      "11:Near 12:Far 13:Here",
    },
    "an array of a module that instances of a generic class include" => {
      "describe([Crate(First).new, Crate(Second).new, Third.new] of Sound)",
      "9:Crate(First) 9:Crate(Second) 3:Third",
    },
    "Array#<<" => {
      "list = [] of Sound; list << First.new; list << Second.new; list << Third.new; describe(list)",
      "1:First 2:Second 3:Third",
    },
    "Array#push" => {
      "list = [] of Sound; list.push First.new; list.push Second.new; list.push Third.new; describe(list)",
      "1:First 2:Second 3:Third",
    },
    "Array#+" => {
      "describe(([First.new] of Sound) + ([Second.new] of Sound) + ([Third.new] of Sound))",
      "1:First 2:Second 3:Third",
    },
    "a block that receives the array and stores into it" => {
      "list = [] of Sound; list.tap { |l| l << First.new }; list.tap { |l| l << Second.new }; list.tap { |l| l << Third.new }; describe(list)",
      "1:First 2:Second 3:Third",
    },
    "Array#[]=" => {
      "list = Array(Sound).new(3, Third.new); list[0] = First.new; list[1] = Second.new; describe(list)",
      "1:First 2:Second 3:Third",
    },
    "Array#unshift" => {
      "list = Array(Sound).new(1, Third.new); list.unshift Second.new; list.unshift First.new; describe(list)",
      "1:First 2:Second 3:Third",
    },
    "Array#concat" => {
      "list = [] of Sound; list.concat [First.new]; list.concat [Second.new]; list.concat [Third.new]; describe(list)",
      "1:First 2:Second 3:Third",
    },
    "Array#insert" => {
      "list = Array(Sound).new(1, Third.new); list.insert 0, Second.new; list.insert 0, First.new; describe(list)",
      "1:First 2:Second 3:Third",
    },
    "Array#fill" => {
      "list = Array(Sound).new(3, Third.new); list.fill(First.new, 0, 1); list.fill(Second.new, 1, 1); describe(list)",
      "1:First 2:Second 3:Third",
    },
    "Array.new(size, value)" => {
      "describe(Array(Sound).new(1, First.new) + Array(Sound).new(1, Second.new) + Array(Sound).new(1, Third.new))",
      "1:First 2:Second 3:Third",
    },
    "Array.new(size) with a block" => {
      "describe(Array(Sound).new(1) { First.new } + Array(Sound).new(1) { Second.new } + Array(Sound).new(1) { Third.new })",
      "1:First 2:Second 3:Third",
    },
    "a Deque" => {
      "deque = Deque(Sound).new; deque << Second.new; deque << Third.new; deque.unshift First.new; describe(deque)",
      "1:First 2:Second 3:Third",
    },
    "a StaticArray" => {
      "list = StaticArray(Sound, 3).new { Third.new.as(Sound) }; list[0] = First.new; list[1] = Second.new; describe(list)",
      "1:First 2:Second 3:Third",
    },
    "StaticArray.new(value)" => {
      "describe(StaticArray(Sound, 1).new(First.new).to_a + StaticArray(Sound, 1).new(Second.new).to_a + StaticArray(Sound, 1).new(Third.new).to_a)",
      "1:First 2:Second 3:Third",
    },
    "Slice.new(size, value)" => {
      "describe(Slice(Sound).new(1, First.new).to_a + Slice(Sound).new(1, Second.new).to_a + Slice(Sound).new(1, Third.new).to_a)",
      "1:First 2:Second 3:Third",
    },
    "a Slice" => {
      "slice = Slice(Sound).new(3) { Third.new.as(Sound) }; slice[0] = First.new; slice[1] = Second.new; describe(slice)",
      "1:First 2:Second 3:Third",
    },
    "a Channel" => {
      "channel = Channel(Sound).new(3); channel.send First.new; channel.send Second.new; channel.send Third.new; describe([channel.receive, channel.receive, channel.receive])",
      "1:First 2:Second 3:Third",
    },
    "Pointer#value= called from a def" => {
      "place = Pointer(Sound).malloc(3); put(place, First.new); put(place + 1, Second.new); put(place + 2, Third.new); describe(Slice.new(place, 3))",
      "1:First 2:Second 3:Third",
    },
    "Pointer#[]=" => {
      "place = Pointer(Sound).malloc(3); place[0] = First.new; place[1] = Second.new; place[2] = Third.new; describe(Slice.new(place, 3))",
      "1:First 2:Second 3:Third",
    },
    "Pointer.malloc(size, value)" => {
      "describe([Pointer(Sound).malloc(1, First.new).value, Pointer(Sound).malloc(1, Second.new).value, Pointer(Sound).malloc(1, Third.new).value])",
      "1:First 2:Second 3:Third",
    },
    "a write after Pointer#realloc" => {
      "place = Pointer(Sound).malloc(1).realloc(3); place[0] = First.new; place[1] = Second.new; place[2] = Third.new; describe(Slice.new(place, 3))",
      "1:First 2:Second 3:Third",
    },
    "a pointer to an instance variable" => {
      "keeper = Keeper.new(Third.new); place = pointerof(keeper.@sound); put(place, First.new); first = keeper.sound; put(place, Second.new); describe([first, keeper.sound])",
      "1:First 2:Second",
    },
  }.each do |label, (body, expected)|
    it "stores each class with its own type id: #{label}" do
      run_pointer_write_program(body).should eq(expected)
    end
  end

  # Neighbors of issue #580 that store a class without a pointer write:
  # the mixed union is the type of a node there (an instance variable, an
  # argument, a tuple element), so these were right before the repair too.
  {
    "Hash values" => {
      %(hash = {} of String => Sound; hash["a"] = First.new; hash["b"] = Second.new; hash["c"] = Third.new; describe(hash.values)),
      "1:First 2:Second 3:Third",
    },
    "a Set" => {
      "set = Set(Sound).new; set << First.new; set << Second.new; set << Third.new; describe(set.to_a)",
      "1:First 2:Second 3:Third",
    },
    "a Tuple" => {
      "tuple : {Sound, Sound, Sound} = {First.new, Second.new, Third.new}; describe(tuple.to_a)",
      "1:First 2:Second 3:Third",
    },
    "a class field of the module type" => {
      "keeper = Keeper.new(First.new); first = keeper.sound; keeper.sound = Second.new; describe([first, keeper.sound, Keeper.new(Third.new).sound])",
      "1:First 2:Second 3:Third",
    },
    "a struct field of the module type" => {
      "describe([KeeperStruct.new(First.new).sound, KeeperStruct.new(Second.new).sound, KeeperStruct.new(Third.new).sound])",
      "1:First 2:Second 3:Third",
    },
  }.each do |label, (body, expected)|
    it "stores each class with its own type id without a pointer write: #{label}" do
      run_pointer_write_program(body).should eq(expected)
    end
  end

  it "keeps apart the copies of Pointer#[]= and Array#<< that write to a mixed union, and shares those that write to a base class or a module of classes" do
    code = POINTER_WRITE_TYPES + %(
      sounds = [] of Sound
      sounds << First.new
      sounds << Second.new
      sounds << Third.new
      bases = [] of Base
      bases << Left.new
      bases << Right.new
      voices = [] of Voice
      voices << Loud.new
      voices << Quiet.new
      describe(sounds) + describe(bases) + describe(voices)
      )
    sharing = analyze_shapes(code)
    # A copy for each of `First`, `Second` and `Third`, each with its own function.
    copies_and_shared(sharing, "Pointer(Sound)", "[]=", %w[First Second Third]).should eq({3, 0})
    copies_and_shared(sharing, "Array(Sound)", "<<", %w[First Second Third]).should eq({3, 0})
    # A copy for each class, and the second uses the function of the first.
    copies_and_shared(sharing, "Pointer(Base)", "[]=", %w[Left Right]).should eq({2, 1})
    copies_and_shared(sharing, "Array(Base)", "<<", %w[Left Right]).should eq({2, 1})
    copies_and_shared(sharing, "Pointer(Voice)", "[]=", %w[Loud Quiet]).should eq({2, 1})
    copies_and_shared(sharing, "Array(Voice)", "<<", %w[Loud Quiet]).should eq({2, 1})
    run(code).to_string.should eq("1:First 2:Second 3:Third21:Left 22:Right31:Loud 32:Quiet")
  end

  # The value side of issue #580: the value is a pointer to an interchangeable
  # class, and the slot is a module that `Pointer` or `Value` includes. The
  # store writes the type id of the pointer type, which the walk did not note
  # as a source. Before that repair the second pointer came back with the type
  # of the first one, also from instance variables and `Hash` values.
  {
    "an array literal" => {
      %q(types_of([first, second, 1] of Slot)),
      "Pointer(First) Pointer(Second) Int32",
    },
    "Array#<<" => {
      %q(list = [] of Slot; list << first; list << second; types_of(list) + " #{list[1].is_a?(Pointer(Second))}"),
      "Pointer(First) Pointer(Second) true",
    },
    "Pointer#[]=" => {
      %q(place = Pointer(Slot).malloc(2); place[0] = first; place[1] = second; types_of([place[0], place[1]])),
      "Pointer(First) Pointer(Second)",
    },
    "a field setter" => {
      %q(keeper = Keeper.new(1); keeper.slot = first; held = keeper.slot; keeper.slot = second; types_of([held, keeper.slot])),
      "Pointer(First) Pointer(Second)",
    },
    "a constructor of a class" => {
      %q(types_of([Keeper.new(first).slot, Keeper.new(second).slot])),
      "Pointer(First) Pointer(Second)",
    },
    "a constructor of a struct" => {
      %q(types_of([KeeperStruct.new(first).slot, KeeperStruct.new(second).slot])),
      "Pointer(First) Pointer(Second)",
    },
    "a class variable setter" => {
      %q(ClassSide.slot = first; held = ClassSide.slot; ClassSide.slot = second; types_of([held, ClassSide.slot])),
      "Pointer(First) Pointer(Second)",
    },
    "Hash values" => {
      %q(hash = {} of String => Slot; hash["a"] = first; hash["b"] = second; types_of(hash.values)),
      "Pointer(First) Pointer(Second)",
    },
    "a nilable slot" => {
      %q(list = [] of Slot?; list << first; list << second; list << nil; types_of(list)),
      "Pointer(First) Pointer(Second) Nil",
    },
    "a module that Value includes" => {
      %q(list = [] of Printed; list << first; list << second; list << 1; types_of(list)),
      "Pointer(First) Pointer(Second) Int32",
    },
    "an instance of a generic module" => {
      %q(list = [] of Ported(Int32); list << first; list << second; list << 1; types_of(list)),
      "Pointer(First) Pointer(Second) Int32",
    },
    "pointers to pointers" => {
      %q(list = [] of Slot; list << Pointer(Pointer(First)).new(8_u64); list << Pointer(Pointer(Second)).new(8_u64); types_of(list)),
      "Pointer(Pointer(First)) Pointer(Pointer(Second))",
    },
    "pointers to instances of a generic class" => {
      %q(list = [] of Slot; list << Pointer(Crate(First)).new(8_u64); list << Pointer(Crate(Second)).new(8_u64); types_of(list)),
      "Pointer(Crate(First)) Pointer(Crate(Second))",
    },
  }.each do |label, (body, expected)|
    it "stores each pointer type with its own type id: #{label}" do
      run_value_kind_program(body).should eq(expected)
    end
  end

  # The other kinds of value whose type names an interchangeable class, each
  # stored through `Array#<<` into a mixed union. The value side needed no
  # repair for these: the class or the generic class instance is noted as a
  # source, or the type pins the def.
  {
    "classes" => {
      %q(list = [] of Slot; list << Member.new; list << Guest.new; types_of(list)),
      "Member Guest",
    },
    "nilable classes" => {
      %q(list = [] of Slot?; list << (ARGV.size > 9 ? nil : Member.new); list << (ARGV.size > 9 ? nil : Guest.new); types_of(list)),
      "Member Guest",
    },
    "instances of a generic class" => {
      %q(list = [] of Slot; list << Holder(First).new; list << Holder(Second).new; types_of(list)),
      "Holder(First) Holder(Second)",
    },
    "instances of a generic class with a subclass" => {
      %q(list = [] of Slot; list << SmallHolder(First).new.as(Holder(First)); list << SmallHolder(Second).new.as(Holder(Second)); types_of(list)),
      "SmallHolder(First) SmallHolder(Second)",
    },
    "nilable pointers" => {
      %q(list = [] of Slot?; list << (ARGV.size > 9 ? nil : first); list << (ARGV.size > 9 ? nil : second); types_of(list)),
      "Pointer(First) Pointer(Second)",
    },
    "tuples" => {
      %q(list = [] of {First} | {Second} | Int32; list << {First.new}; list << {Second.new}; list.map { |value| value.is_a?(Tuple) ? value[0].class.to_s : "none" }.join(" ")),
      "First Second",
    },
    "named tuples" => {
      %q(list = [] of {a: First} | {a: Second} | Int32; list << {a: First.new}; list << {a: Second.new}; list.map { |value| value.is_a?(NamedTuple) ? value[:a].class.to_s : "none" }.join(" ")),
      "First Second",
    },
    "procs" => {
      %q(list = [] of Slot; list << ->(x : First) { 1 }; list << ->(x : Second) { 1 }; types_of(list)),
      "Proc(First, Int32) Proc(Second, Int32)",
    },
    "static arrays" => {
      %q(list = [] of StaticArray(First, 1) | StaticArray(Second, 1) | Int32; list << StaticArray(First, 1).new(First.new); list << StaticArray(Second, 1).new(Second.new); types_of(list)),
      "StaticArray(First, 1) StaticArray(Second, 1)",
    },
    "slices" => {
      %q(list = [] of Slice(First) | Slice(Second) | Int32; list << Slice.new(1, First.new); list << Slice.new(1, Second.new); types_of(list)),
      "Slice(First) Slice(Second)",
    },
    "instances of a generic struct" => {
      %q(list = [] of Slot; list << Wrapped.new(First.new); list << Wrapped.new(Second.new); types_of(list)),
      "Wrapped(First) Wrapped(Second)",
    },
    "metaclasses" => {
      %q(list = [] of First.class | Second.class | Int32; list << First; list << Second; list << 1; list.map(&.to_s).join(" ")),
      "First Second 1",
    },
  }.each do |label, (body, expected)|
    it "stores each kind of value with its own type id: #{label}" do
      run_value_kind_program(body).should eq(expected)
    end
  end

  it "keeps apart the defs that store pointers to different classes, and shares those whose slot holds no pointer" do
    code = VALUE_KIND_TYPES + %(
      def pass(place, other : Int32 | String) : Int32
        place.null? ? 0 : other.is_a?(Int32) ? other : 2
      end

      list = [] of Slot
      list << first
      list << second
      other = ARGV.size > 9 ? "two" : 1
      pass(first, other)
      pass(second, other)
      types_of(list)
      )
    sharing = analyze_shapes(code)
    list_of_pointers = ["Pointer(First)", "Pointer(Second)"]
    copies_and_shared(sharing, "Array(Slot)", "<<", list_of_pointers).should eq({2, 0})
    copies_and_shared(sharing, "Pointer(Slot)", "[]=", list_of_pointers).should eq({2, 0})
    list_of_passes = sharing.shapes.select { |shape| shape.typed_def.name == "pass" }
    list_of_passes.size.should eq(2)
    list_of_passes.count { |shape| sharing.representative?(shape.typed_def) }.should eq(1)
    run(code).to_string.should eq("Pointer(First) Pointer(Second)")
  end

  it "generates one function less for the writes through a pointer to a base class, and none less for a mixed union" do
    types = %(
      module Sound
      end

      abstract class Base
        include Sound
      end

      class First < Base
      end

      class Second < Base
      end

      struct Third
        include Sound
      end

      def put(place, value)
        place.value = value
      end
      )
    to_base = types + %(
      place = Pointer(Base).malloc(1_u64)
      put(place, First.new)
      put(place, Second.new)
      )
    to_mixed_union = types + %(
      place = Pointer(Sound).malloc(1_u64)
      put(place, First.new)
      put(place, Second.new)
      )
    # `put` of the second class uses the function of the first.
    (generated_functions(to_base, share: false) - generated_functions(to_base, share: true)).should eq(1)
    (generated_functions(to_mixed_union, share: false) - generated_functions(to_mixed_union, share: true)).should eq(0)
  end
end
