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

# `pick` returns a union of three proc types. Only one of them is `Proc(Nil)`.
private def procs_source : String
  <<-'CRYSTAL'
    def pick(number : Int32)
      if number == 0
        -> { puts "number"; 1 }
      elsif number == 1
        -> { puts "nothing"; nil }
      else
        -> { puts "text"; "text" }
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

    it "refuses a type test for a module" do
      expect_refusal(16, "runtime type tests for Loud", <<-CRYSTAL)
        module Loud
        end
        class Cat
          include Loud
        end
        class Dog
          include Loud
        end
        class Holder
          def initialize(@pet : Loud | String)
          end
          def pet : Loud | String
            @pet
          end
        end
        puts Holder.new(Cat.new).pet.is_a?(Loud)
        CRYSTAL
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
    it "adapts each side of a two-member union in either order in plain and release" do
      source = <<-'CRYSTAL'
        def pick(number : Int32)
          number == 0 ? -> { puts "a"; 1 } : -> { puts "b"; nil }
        end
        def reversed(number : Int32)
          number == 0 ? -> { puts "b"; nil } : -> { puts "a"; 1 }
        end
        job : Proc(Nil) = pick(0)
        job.call
        job = pick(-1)
        job.call
        job = reversed(0)
        job.call
        job = reversed(1)
        job.call
        CRYSTAL
      expected = "a\nb\nb\na\n"
      run_managed_source(source).should eq(expected)
      run_managed_source(source, release: true).should eq(expected)
    end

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

    it "wraps each member of a union in a local and a closured variable" do
      source = <<-'CRYSTAL'
        index = 0
        job : Proc(Nil) = pick(index)
        while index < 3
          job = pick(index)
          job.call
          index += 1
        end
        shared : Proc(Nil) = pick(0)
        again = -> { shared.call; 5 }
        puts again.call
        change = -> { shared = pick(2); nil }
        change.call
        puts again.call
        shared.call
        CRYSTAL
      run_managed_source("#{procs_source}\n#{source}").should eq("number\nnothing\ntext\nnumber\n5\ntext\n5\ntext\n")
    end

    it "wraps each member of a union in a return and an early return" do
      source = <<-'CRYSTAL'
        def give(number : Int32) : Proc(Nil)
          pick(number)
        end
        def give_early(number : Int32) : Proc(Nil)
          return pick(number) if number < 2
          -> { puts "late"; nil }
        end
        index = 0
        while index < 3
          give(index).call
          give_early(index).call
          index += 1
        end
        CRYSTAL
      difference = "The native compiler stops with an invalid LLVM module"
      output = run_managed_source("#{procs_source}\n#{source}", native_difference: difference)
      output.should eq("number\nnumber\nnothing\nnothing\ntext\nlate\n")
    end

    it "wraps each member of a union in a nilable result, a yield and a block result" do
      source = <<-'CRYSTAL'
        def find(number : Int32) : Proc(Nil)?
          return nil if number == 1
          pick(number)
        end
        def twice(& : Proc(Nil) ->) : Nil
          yield pick(0)
          yield pick(2)
        end
        def make(& : -> Proc(Nil)) : Nil
          job = yield
          job.call
        end
        index = 0
        while index < 3
          if job = find(index)
            job.call
          else
            puts "none"
          end
          index += 1
        end
        twice { |job| job.call }
        make { pick(1) }
        CRYSTAL
      run_managed_source("#{procs_source}\n#{source}").should eq("number\nnone\ntext\nnumber\ntext\nnothing\n")
    end

    it "wraps each member of a union in an instance variable" do
      source = <<-'CRYSTAL'
        class Button
          @on_click : Proc(Nil)
          @on_hold : Proc(Nil)?
          def initialize(number : Int32)
            @on_click = pick(number)
            @on_hold = nil
          end
          def replace(number : Int32) : Nil
            @on_click = pick(number)
            @on_hold = pick(number)
          end
          def click : Nil
            @on_click.call
            if job = @on_hold
              job.call
            end
          end
        end
        button = Button.new(0)
        button.click
        button.replace(1)
        button.click
        button.replace(2)
        button.click
        CRYSTAL
      run_managed_source("#{procs_source}\n#{source}").should eq("number\nnothing\nnothing\ntext\ntext\n")
    end

    it "wraps a proc in an array element, a hash value and a struct field" do
      source = <<-'CRYSTAL'
        struct Task
          def initialize(@job : Proc(Nil), @count : Int32)
          end
          def run : Nil
            @job.call
            puts @count
          end
        end
        list_of_jobs = [-> { puts "first"; 1 }] of Proc(Nil)
        list_of_jobs << -> { puts "second"; "text" }
        list_of_jobs[0] = -> { puts "third"; 2.5 }
        list_of_jobs.each { |job| job.call }
        table = {} of String => Proc(Nil)
        table["a"] = -> { puts "fourth"; 'x' }
        table["a"].call
        task = Task.new(-> { puts "fifth"; true }, 3)
        copy = task
        task = Task.new(-> { puts "sixth"; nil }, 4)
        copy.run
        task.run
        mixed = [-> { puts "seventh"; 1 }, -> { puts "eighth"; nil }]
        job : Proc(Nil) = mixed[1]
        job.call
        job = mixed[0]
        job.call
        CRYSTAL
      run_managed_source(source).should eq("third\nsecond\nfourth\nfifth\n3\nsixth\n4\neighth\nseventh\n")
    end

    it "calls each member of a union passed as an argument" do
      source = <<-'CRYSTAL'
        def run(job) : Nil
          job.call
        end
        run(pick(2))
        run(pick(1))
        run(pick(0))
        flag = "a" == "a"
        result = (flag ? -> { nil } : -> { 1 }).call
        puts result.nil?
        result = (flag ? -> { 1 } : -> { nil }).call
        puts result.nil?
        def attempt(job : Proc(Int32)) : Nil
          puts job.call
        rescue error
          puts error.message
        end
        attempt(flag ? -> { raise "stopped" } : -> { 7 })
        attempt(flag ? -> { 7 } : -> { raise "stopped" })
        CRYSTAL
      run_managed_source("#{procs_source}\n#{source}").should eq("text\nnothing\nnumber\ntrue\nfalse\nstopped\n7\n")
    end

    it "selects the stored signature for both definition orders and either member" do
      source = <<-'CRYSTAL'
        def run(job : Proc(Nil)) : Nil
          puts "nil proc"
          job.call
        end
        def run(job : Proc(Int32)) : Nil
          puts job.call
        end
        def reverse(job : Proc(Int32)) : Nil
          puts job.call
        end
        def reverse(job : Proc(Nil)) : Nil
          puts "nil proc"
          job.call
        end
        def check(flag : Bool) : Nil
          job = flag ? -> { puts "one"; 1 } : -> { puts "two"; nil }
          run(job)
          reverse(job)
        end
        check(true)
        check(false)
        CRYSTAL
      expected = "one\n1\none\n1\nnil proc\ntwo\nnil proc\ntwo\n"
      run_managed_source(source).should eq(expected)
      run_managed_source(source, release: true).should eq(expected)
    end

    it "matches a string result on an instance before adapting a callback" do
      source = <<-'CRYSTAL'
        class Selector
          def consume(job : Proc(Nil)) : Nil
            puts "nil proc"
            job.call
          end
          def consume(job : Proc(String)) : Nil
            puts job.call
          end
        end
        def check(flag : Bool) : Nil
          job = flag ? -> { "text" } : -> { puts "void"; nil }
          Selector.new.consume(job)
        end
        check(true)
        check(false)
        CRYSTAL
      expected = "text\nnil proc\nvoid\n"
      run_managed_source(source).should eq(expected)
      run_managed_source(source, release: true).should eq(expected)
    end

    it "preserves the callback parameter and second argument on a class method" do
      source = <<-'CRYSTAL'
        class Worker
          def self.dispatch(job : Proc(Int32, Nil), value : Int32) : Nil
            puts "discard"
            job.call(value)
          end

          def self.dispatch(job : Proc(Int32, Int32), value : Int32) : Nil
            puts job.call(value)
          end
        end

        def check(flag : Bool) : Nil
          job = flag ? ->(number : Int32) { number + 1 } : ->(number : Int32) { puts number; nil }
          Worker.dispatch(job, 4)
        end
        check(true)
        check(false)
        CRYSTAL
      expected = "5\ndiscard\n4\n"
      run_managed_source(source).should eq(expected)
      run_managed_source(source, release: true).should eq(expected)
    end

    it "chooses among three distinct callback signatures" do
      source = <<-'CRYSTAL'
        def select_callback(job : Proc(Nil)) : Nil
          puts "discard"
          job.call
        end

        def select_callback(job : Proc(String)) : Nil
          puts job.call
        end

        def select_callback(job : Proc(Int32)) : Nil
          puts job.call
        end

        def check(number : Int32) : Nil
          job = if number == 0
            -> { 7 }
          elsif number == 1
            -> { puts "empty"; nil }
          else
            -> { "text" }
          end
          select_callback(job)
        end

        check(0)
        check(1)
        check(2)
        CRYSTAL
      expected = "7\ndiscard\nempty\ntext\n"
      run_managed_source(source).should eq(expected)
      run_managed_source(source, release: true).should eq(expected)
    end

    it "checks both arguments when either can change the overload" do
      source = <<-'CRYSTAL'
        def run(job : Proc(Nil), side : String) : Nil
          puts "nil string"
        end
        def run(job : Proc(Int32), side : String) : Nil
          puts "int string"
        end
        def run(job : Proc(Nil), side : Int32) : Nil
          puts "nil integer"
        end
        def run(job : Proc(Int32), side : Int32) : Nil
          puts "int integer"
        end
        def check(first : Bool, second : Bool) : Nil
          job = first ? -> { 42 } : -> { nil }
          run(job, (second ? "word" : 42))
        end
        check(true,true)
        check(true,false)
        check(false,true)
        check(false,false)
        CRYSTAL
      expected = "int string\nint integer\nnil string\nnil integer\n"
      run_managed_source(source).should eq(expected)
      run_managed_source(source, release: true).should eq(expected)
    end

    it "keeps an ordinary string argument distinct from two callback types" do
      source = <<-'CRYSTAL'
        def choose(job : Proc(Nil)) : Nil
          puts "nil proc"
        end
        def choose(job : Proc(Int32)) : Nil
          puts job.call
        end
        def choose(job : String) : Nil
          puts job
        end
        def check(number : Int32) : Nil
          value = if number == 0
            -> { 1 }
          elsif number == 1
            -> { nil }
          else
            "text"
          end
          choose(value)
        end
        check(0)
        check(1)
        check(2)
        CRYSTAL
      expected = "1\nnil proc\ntext\n"
      run_managed_source(source).should eq(expected)
      run_managed_source(source, release: true).should eq(expected)
    end

    it "preserves a captured callback's signature across a result-discarding assignment" do
      source = <<-'CRYSTAL'
        def pick(job : Proc(Nil)) : Nil
          puts "discard"
          job.call
        end
        def pick(job : Proc(Int32)) : Nil
          puts job.call
        end
        def exercise(flag : Bool) : Nil
          count = 0
          job = flag ? -> { count += 1 } : -> { count += 10; nil }
          pick(job)
          narrowed : Proc(Nil) = job
          narrowed.call
          pick(job)
          puts count
        end
        exercise(true)
        exercise(false)
        CRYSTAL
      expected = "1\n3\n3\ndiscard\ndiscard\n30\n"
      run_managed_source(source).should eq(expected)
      run_managed_source(source, release: true).should eq(expected)
    end

    it "compares exact callback signatures before an unrestricted fallback" do
      source = <<-'CRYSTAL'
        def choose(job : Proc(Nil)) : Nil
          puts "void"
        end
        def choose(job) : Nil
          puts "fallback"
        end
        def check(flag : Bool) : Nil
          active = flag ? -> { 1 } : -> { nil }
          choose(active)
        end
        check(true)
        check(false)
        CRYSTAL
      expected = "fallback\nvoid\n"
      run_managed_source(source).should eq(expected)
      run_managed_source(source, release: true).should eq(expected)
    end

    it "checks a proc inside a union restriction against its stored type" do
      source = <<-'CRYSTAL'
        def choose(job : Proc(Nil) | String) : Nil
          puts "fallback"
        end
        def choose(job : Proc(Int32)) : Nil
          puts "int"
        end
        def check(flag : Bool) : Nil
          active = flag ? -> { 1 } : -> { nil }
          choose(active)
        end
        check(true)
        check(false)
        CRYSTAL
      expected = "int\nfallback\n"
      run_managed_source(source).should eq(expected)
      run_managed_source(source, release: true).should eq(expected)
    end

    it "preserves the nil arm beside a result and a result-discarding callback" do
      source = <<-'CRYSTAL'
        def choose(job : Proc(Nil)) : Nil
          puts "void"
        end
        def choose(job : Proc(Int32)) : Nil
          puts "int"
        end
        def choose(job : Nil) : Nil
          puts "fallback"
        end
        def check(flag : Bool, second : Bool) : Nil
          active = flag ? -> { nil } : -> { 1 }
          active = nil if second
          choose(active)
        end
        check(true, false)
        check(false, false)
        check(true, true)
        CRYSTAL
      expected = "void\nint\nfallback\n"
      run_managed_source(source).should eq(expected)
      run_managed_source(source, release: true).should eq(expected)
    end

    it "distinguishes a nonreturning callback from one that returns nil" do
      source = <<-'CRYSTAL'
        def choose(job : Proc(Nil)) : Nil
          puts "void"
        end
        def choose(job : Proc(NoReturn)) : Nil
          puts "raise"
        end
        def check(flag : Bool) : Nil
          active = flag ? -> { nil } : -> { raise "stop" }
          choose(active)
        end
        check(true)
        check(false)
        CRYSTAL
      expected = "void\nraise\n"
      run_managed_source(source).should eq(expected)
      run_managed_source(source, release: true).should eq(expected)
    end

    it "refuses an absent argument or a union with an incompatible callback arity" do
      definitions = <<-'CRYSTAL'
        def run(job : Proc(Nil)) : Nil
        end
        def run(job : Proc(Int32)) : Nil
        end
        CRYSTAL
      expect_raises(ManagedCompilationError, /wrong number of arguments/) do
        compile_refusal("#{definitions}\nrun")
      end
      wrong = %q(job = "a" == "a" ? ->(number : Int32) { number } : -> { nil })
      expect_raises(ManagedCompilationError, /no overload matches|expected argument/) do
        compile_refusal("#{definitions}\n#{wrong}\nrun(job)")
      end
    end

    it "refuses a type test that a wrapped proc would answer differently" do
      source = "job = \"a\" == \"a\" ? -> { 1 } : -> { nil }\nputs job.is_a?(Proc(Nil))"
      expect_refusal(2, "runtime type tests for Proc(Nil)", source)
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

describe "WasmGC callback representation at a storage boundary" do
  before_each { require_wasm_gc_tools }

  it "converts the single nullable signature in a buffer, hash and proc argument" do
    source = <<-'CRYSTAL'
      jobs = Array(Proc(Nil)?).new(1_u8)
      jobs << -> { puts "first"; 1 }
      puts jobs[0].is_a?(Proc(Nil))
      jobs << nil
      puts jobs.size
      puts jobs[1].nil?
      if job = jobs[0]
        job.call
      end
      jobs[1_u32] = -> { puts "second"; 2 }
      if job = jobs[1]
        job.call
      end
      table = {} of String => Proc(Nil)?
      table["job"] = -> { puts "hash"; 3 }
      if job = table["job"]
        job.call
      end
      invoke = ->(job : Proc(Nil)?) { job.call if job }
      invoke.call(-> { puts "argument"; 4 })
      invoke.call(nil)
      puts "done"
      CRYSTAL
    expected = "true\n2\ntrue\nfirst\nsecond\nhash\nargument\ndone\n"
    run_managed_source(source).should eq(expected)
    run_managed_source(source, release: true).should eq(expected)
  end

  it "keeps the original mixed tag through growth and adapts only a narrowed call" do
    source = <<-'CRYSTAL'
      def read(value : Proc(Nil) | String) : Nil
        puts value.is_a?(Proc(Nil))
        if value.is_a?(String)
          puts value
        else
          value.call
        end
      end
      jobs = [] of Proc(Nil) | String
      jobs << -> { puts "first"; 1 }
      read(jobs[0])
      jobs << "next"
      read(jobs[0])
      read(jobs[1])
      jobs[0_u32] = -> { puts "exact"; nil }
      read(jobs[0])
      table = {} of String => (Proc(Nil) | String)
      table["task"] = -> { puts "hash"; 2 }
      stored = table["task"]
      puts stored.is_a?(Proc(Nil))
      stored.call unless stored.is_a?(String)
      invoke = ->(job : Proc(Nil) | String) { puts job.is_a?(Proc(Nil)); job.call unless job.is_a?(String) }
      invoke.call(-> { puts "argument"; 3 })
      CRYSTAL
    expected = "false\nfirst\nfalse\nfirst\nfalse\nnext\ntrue\nexact\nfalse\nhash\nfalse\nargument\n"
    run_managed_source(source).should eq(expected)
    run_managed_source(source, release: true).should eq(expected)
  end

  it "moves a mixed input into a wider slot without replacing its callback tag" do
    source = <<-'CRYSTAL'
      def choose_job(flag : Bool) : Proc(Int32) | String
        flag ? -> { puts "called"; 42 } : "text"
      end
      values = [] of Proc(Nil) | String
      values << choose_job(true)
      puts values[0].is_a?(Proc(Nil))
      values << choose_job(false)
      first = values[0]
      puts first.is_a?(Proc(Nil))
      first.call unless first.is_a?(String)
      second = values[1]
      puts second if second.is_a?(String)
      CRYSTAL
    expected = "false\nfalse\ncalled\ntext\n"
    run_managed_source(source).should eq(expected)
    run_managed_source(source, release: true).should eq(expected)
  end

  it "returns the assigned value with its own type alongside the wider storage" do
    source = <<-'CRYSTAL'
      values = [] of Int32 | String
      values << "old"
      value = (values[0_u32] = 41)
      puts value + 1
      table = {} of String => (Int32 | String)
      number = (table["key"] = 9)
      puts number + 1
      jobs = [] of Proc(Nil) | String
      jobs << "start"
      written = (jobs[0_u32] = -> { puts "ran"; 19 })
      puts written.call
      stored = jobs[0]
      puts stored.is_a?(Proc(Nil))
      stored.call unless stored.is_a?(String)
      CRYSTAL
    expected = "42\n10\nran\n19\nfalse\nran\n"
    run_managed_source(source).should eq(expected)
    run_managed_source(source, release: true).should eq(expected)
  end
end
