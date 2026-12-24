require "./spec_helper"

private def classes_source : String
  <<-'CRYSTAL'
    class Animal
      def speak : String
        "..."
      end
    end
    class Cat < Animal
      def speak : String
        "meow"
      end
    end
    class Dog < Animal
      def speak : String
        "woof"
      end
    end
    CRYSTAL
end

# Each program must print what a native build prints or end in a source error.
describe "wasm32-gc conversions" do
  before_each { require_wasm_gc_tools }

  describe "class values" do
    it "calls one known class and refuses a choice between two" do
      known = <<-'CRYSTAL'
        def build(kind : Animal.class) : String
          kind.new.speak
        end
        kind = Dog
        puts kind.new.speak
        puts build(Cat)
        puts build(Animal)
        list_of_kinds = [Cat, Cat]
        puts list_of_kinds[1].new.speak
        CRYSTAL
      run_managed_source("#{classes_source}\n#{known}").should eq("woof\nmeow\n...\nmeow\n")
      expect_refusal(16, "class values that vary at runtime: Animal+.class", <<-CRYSTAL)
        #{classes_source}
        kind = "a" == "b" ? Cat : Dog
        puts kind.new.speak
        CRYSTAL
    end

    it "refuses unrelated classes and a class or nil where they arise" do
      source = "class Cat\nend\nclass Dog\nend\nflag = \"a\" == \"b\"\n"
      expect_refusal(6, "class values that vary at runtime: (Cat.class | Dog.class)", "#{source}kind = flag ? Cat : Dog\nkind.new")
      expect_refusal(6, "class values that vary at runtime: (Cat.class | Nil)", "#{source}kind = flag ? Cat : nil\nputs \"none\" unless kind")
    end

    it "refuses an array of classes, a class argument and a class field" do
      expect_refusal(16, "class values that vary at runtime", "#{classes_source}\nputs [Cat, Dog][1].new.speak")
      expect_refusal(20, "class values that vary at runtime", <<-CRYSTAL)
        #{classes_source}
        class Kennel
          def initialize(@kind : Animal.class)
          end
        end
        Kennel.new(Dog)
        CRYSTAL
    end
  end

  describe "procs" do
    it "discards a scalar and a reference result in a local, a field and an argument" do
      source = <<-'CRYSTAL'
        class Button
          def initialize(@on_click : Proc(Int32, Nil))
          end
          def click(count : Int32) : Nil
            @on_click.call(count)
          end
        end
        def twice(action : Proc(Int32, Nil)) : Nil
          action.call(1)
          action.call(2)
        end
        total = 0
        add = ->(count : Int32) { total += count }
        name = ->(count : Int32) { puts count; "text" }
        local : Proc(Int32, Nil) = add
        local.call(5)
        puts total
        local = name
        local.call(6)
        Button.new(add).click(7)
        Button.new(name).click(8)
        twice(add)
        twice(name)
        puts total
        CRYSTAL
      run_managed_source(source).should eq("5\n6\n8\n1\n2\n15\n")
    end

    it "discards the result inside a nilable proc and a captured block" do
      source = <<-'CRYSTAL'
        def keep(&block : Int32 -> Nil) : Proc(Int32, Nil)
          block
        end
        class Button
          @on_click : Proc(Nil)?
          def initialize
            @on_click = nil
          end
          def on_click(action : Proc(Nil)?) : Nil
            @on_click = action
          end
          def click : Nil
            if action = @on_click
              action.call
            else
              puts "idle"
            end
          end
        end
        keep { |count| puts count; count * 2 }.call(4)
        button = Button.new
        button.click
        button.on_click(-> { puts "clicked"; 3 })
        button.click
        CRYSTAL
      run_managed_source(source).should eq("4\nidle\nclicked\n")
    end

    it "runs a proc that never returns as a proc with a result" do
      source = <<-'CRYSTAL'
        def stop(text : String) : NoReturn
          raise text
        end
        action : Proc(String, Int32) = ->(text : String) { stop(text) }
        begin
          puts action.call("stopped")
        rescue error
          puts error.message
        end
        CRYSTAL
      run_managed_source(source).should eq("stopped\n")
    end
  end

  describe "blocks" do
    it "inlines a method inside its own block but refuses it inside its own body" do
      nested = <<-'CRYSTAL'
        def visit(depth : Int32, &block : Int32 -> Nil) : Nil
          block.call(depth)
        end
        def twice(&) : Nil
          yield 1
          yield 2
        end
        twice { |left| twice { |right| visit(left * 10 + right) { |value| puts value } } }
        CRYSTAL
      run_managed_source(nested).should eq("11\n12\n21\n22\n")
      expect_refusal(4, "a method with a block that calls itself (visit)", <<-'CRYSTAL')
        def visit(depth : Int32, &block : Int32 -> Nil) : Nil
          block.call(depth)
          if depth > 0
            visit(depth - 1) { |inner| block.call(inner * 10) }
          end
        end
        visit(2) { |value| puts value }
        CRYSTAL
    end

    it "refuses the call that closes a cycle of two methods or passes the block on" do
      expect_refusal(7, "a method with a block that calls itself (outer)", <<-'CRYSTAL')
        def outer(depth : Int32, &block : Int32 -> Nil) : Nil
          block.call(depth)
          inner(depth) { |value| block.call(value + 100) } if depth > 0
        end
        def inner(depth : Int32, &block : Int32 -> Nil) : Nil
          block.call(depth)
          outer(depth - 1) { |value| block.call(value * 2) }
        end
        outer(2) { |value| puts value }
        CRYSTAL
      expect_refusal(3, "a method with a block that calls itself (visit)", <<-'CRYSTAL')
        def visit(depth : Int32, &block : Int32 -> Nil) : Nil
          block.call(depth)
          visit(depth - 1, &block) if depth > 0
        end
        visit(2) { |value| puts value }
        CRYSTAL
    end
  end

  describe "numbers" do
    it "raises one step past Float32 and passes infinity and NaN" do
      source = <<-'CRYSTAL'
        def show(value : Float64) : Nil
          puts value.to_f32!
          puts value.to_f32
        rescue error : OverflowError
          puts error.message
        end
        show(3.4028234663852886e38)
        show(-3.4028234663852886e38)
        show(3.402823466385289e38)
        show(-3.402823466385289e38)
        show(1e308)
        show(1.0 / 0.0)
        show(-1.0 / 0.0)
        show(0.0 / 0.0)
        show(1e-60)
        puts 1.5_f32.to_f64
        CRYSTAL
      largest = "3.4028235e+38"
      expected = "#{largest}\n#{largest}\n-#{largest}\n-#{largest}\n" \
                 "#{largest}\nArithmetic overflow\n-#{largest}\nArithmetic overflow\nInfinity\nArithmetic overflow\n" \
                 "Infinity\nInfinity\n-Infinity\n-Infinity\nNaN\nNaN\n0.0\n0.0\n1.5\n"
      run_managed_source(source).should eq(expected)
      run_managed_source(source, release: true).should eq(expected)
    end

    it "widens a number to the type of a parameter" do
      source = <<-'CRYSTAL'
        def show(value : Int64) : Nil
          puts value
        end
        def show_float(value : Float64) : Nil
          puts value
        end
        def pick(value : Int64, label : String) : Nil
          puts value
          puts label
        end
        def pick(value : Int64, label : Int32) : Nil
          puts value
          puts label + 1
        end
        count = -7
        small = 200_u8
        show(count)
        show(small)
        show(Int32::MIN)
        show_float(count)
        show_float(1.5_f32)
        pick(count, "a" == "a" ? "text" : 3)
        pick(count, "a" == "b" ? "text" : 3)
        CRYSTAL
      run_managed_source(source).should eq("-7\n200\n-2147483648\n-7.0\n1.5\n-7\ntext\n-7\n4\n")
    end
  end
end
