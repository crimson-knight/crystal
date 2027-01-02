require "./spec_helper"

describe "wasm32-gc early exits and exception handlers" do
  before_each { require_wasm_gc_tools }

  describe "#push_target" do
    it "restores the outer target after a nested block exits through cleanup" do
      source = <<-'CRYSTAL'
        def once(& : -> Nil) : Nil
          yield
        end
        def select_value : Int32
          once do
            begin
              break
            ensure
              puts "inner"
            end
          end
          return 7
        ensure
          puts "outer"
        end
        puts select_value
        CRYSTAL
      run_managed_source(source).should eq("inner\nouter\n7\n")
    end

    context "at the boundary" do
      it "resumes the caller after returning from the only active method" do
        source = "def read : Int32\n  return 3\nend\nputs read\nputs \"resumed\""
        run_managed_source(source).should eq("3\nresumed\n")
      end
    end

    context "just past the boundary" do
      it "refuses a return with no enclosing method" do
        expect_raises(ManagedCompilationError, /can't return from top level/) { compile_refusal("return") }
      end
    end
  end

  describe "#exit_target" do
    it "chooses the inner loop before resuming its outer loop" do
      source = <<-'CRYSTAL'
        count = 0
        while count < 2
          count += 1
          while true
            puts count
            break
          end
          next if count == 1
          puts "last"
        end
        CRYSTAL
      run_managed_source(source).should eq("1\n2\nlast\n")
    end

    context "at the boundary" do
      it "keeps the return inside a callback invoked under another function's ensure" do
        source = <<-'CRYSTAL'
          def call(job : Proc(Int32)) : Int32
            job.call
          ensure
            puts "clean"
          end
          puts call(-> { return 42 })
          CRYSTAL
        run_managed_source(source).should eq("clean\n42\n")
      end
    end

    context "just past the boundary" do
      it "rejects a next that would leave a callback for a different loop" do
        expect_raises(ManagedCompilationError, /invalid next/) do
          compile_refusal("while true\n  callback = -> { next 1 }\n  puts callback.call\n  break\nend")
        end
      end
    end
  end

  it "catches either concrete instance of a generic exception and leaves an unrelated one to the fallback" do
    source = <<-'CRYSTAL'
      class MyError(T) < Exception
      end
      def choose(number : Int32) : Nil
        if number == 0
          raise MyError(Int32).new("int")
        elsif number == 1
          raise MyError(String).new("str")
        else
          raise IndexError.new("other")
        end
      rescue error : MyError
        puts error.message
      rescue
        puts "fallback"
      end
      choose(0)
      choose(1)
      choose(2)
      CRYSTAL
    expected = "int\nstr\nfallback\n"
    run_managed_source(source).should eq(expected)
    run_managed_source(source, release: true).should eq(expected)
  end

  it "prefers a concrete rescue arm over the following generic one" do
    source = <<-'CRYSTAL'
      class MyError(T) < Exception
      end
      def run(count : Int32) : Nil
        if count == 0
          raise MyError(Int32).new("int")
        else
          raise MyError(String).new("str")
        end
      rescue error : MyError(Int32)
        puts "concrete"
        puts error.message
      rescue error : MyError
        puts "generic"
        puts error.message
      end
      run(0)
      run(1)
      CRYSTAL
    expected = "concrete\nint\ngeneric\nstr\n"
    run_managed_source(source).should eq(expected)
    run_managed_source(source, release: true).should eq(expected)
  end

  it "runs ensure once per iteration including break" do
    source = <<-'CRYSTAL'
      position = 0
      while position < 3
        begin
          position += 1
          break if position == 2
        ensure
          puts "cleanup"
        end
      end
      puts position
      CRYSTAL
    run_managed_source(source).should eq("cleanup\ncleanup\n2\n")
  end

  it "clears a pending next before the next iteration" do
    source = <<-'CRYSTAL'
      position = 0
      while position < 3
        begin
          position += 1
          next if position == 2
          puts position
        ensure
          puts "cleanup"
        end
      end
      CRYSTAL
    expected = "1\ncleanup\ncleanup\n3\ncleanup\n"
    run_managed_source(source).should eq(expected)
    run_managed_source(source, release: true).should eq(expected)
  end

  it "runs cleanup when a rescue raises" do
    source = <<-'CRYSTAL'
      begin
        begin
          raise "first"
        rescue
          raise "caught"
        ensure
          puts "cleanup"
        end
      rescue error
        puts error.message
      end
      CRYSTAL
    run_managed_source(source).should eq("cleanup\ncaught\n")
  end

  it "keeps else outside the body's rescues" do
    source = <<-'CRYSTAL'
      begin
        begin
          puts "body"
        rescue
          puts "wrong handler"
        else
          raise "outer"
        ensure
          puts "cleanup"
        end
      rescue error
        puts error.message
      end
      CRYSTAL
    expected = "body\ncleanup\nouter\n"
    run_managed_source(source).should eq(expected)
    run_managed_source(source, release: true).should eq(expected)
  end

  it "runs the yielding method's ensure on block break" do
    source = <<-'CRYSTAL'
      def around(&)
        yield
        puts "continued"
      ensure
        puts "cleanup"
      end

      around { break }
      puts "after"
      CRYSTAL
    run_managed_source(source).should eq("cleanup\nafter\n")
  end

  it "returns an Int32 through ensure" do
    source = <<-'CRYSTAL'
      def answer : Int32
        begin
          return 1
        ensure
          puts "cleanup"
        end
      end

      puts answer
      CRYSTAL
    run_managed_source(source).should eq("cleanup\n1\n")
  end

  it "returns from a rescue through ensure" do
    source = <<-'CRYSTAL'
      def answer : Int32
        raise "first"
      rescue
        return 4
      ensure
        puts "cleanup"
      end

      puts answer
      CRYSTAL
    run_managed_source(source).should eq("cleanup\n4\n")
  end

  it "returns from the enclosing method through a yielding method's ensure" do
    source = <<-'CRYSTAL'
      def around(&)
        yield
      ensure
        puts "cleanup"
      end

      def answer : Int32
        around { return 5 }
        0
      end

      puts answer
      CRYSTAL
    run_managed_source(source).should eq("cleanup\n5\n")
  end

  it "forwards an Int32 return through two cleanups in order" do
    source = <<-'CRYSTAL'
      def answer : Int32
        begin
          return 1
        ensure
          puts "inner"
        end
      ensure
        puts "outer"
      end

      puts answer
      CRYSTAL
    expected = "inner\nouter\n1\n"
    run_managed_source(source).should eq(expected)
    run_managed_source(source, release: true).should eq(expected)
  end

  it "propagates a raising ensure after normal completion" do
    source = <<-'CRYSTAL'
      begin
        begin
          puts "body"
        rescue
          puts "wrong handler"
        ensure
          puts "cleanup"
          raise "replacement"
        end
      rescue error
        puts error.message
      end
      CRYSTAL
    run_managed_source(source).should eq("body\ncleanup\nreplacement\n")
  end

  it "abandons a pending return if cleanup raises" do
    source = <<-'CRYSTAL'
      def answer : Int32
        begin
          return 2
        rescue
          puts "wrong handler"
          0
        ensure
          puts "cleanup"
          raise "replacement"
        end
      rescue error
        puts error.message
        3
      end

      puts answer
      CRYSTAL
    run_managed_source(source).should eq("cleanup\nreplacement\n3\n")
  end

  it "abandons a pending break if cleanup raises" do
    source = <<-'CRYSTAL'
      begin
        while true
          begin
            break
          rescue
            puts "wrong handler"
          ensure
            puts "cleanup"
            raise "replacement"
          end
        end
        puts "continued"
      rescue error
        puts error.message
      end
      CRYSTAL
    run_managed_source(source).should eq("cleanup\nreplacement\n")
  end

  it "replaces a propagating exception when cleanup raises" do
    source = <<-'CRYSTAL'
      begin
        begin
          raise "original"
        rescue IndexError
          puts "wrong handler"
        ensure
          puts "cleanup"
          raise IndexError.new("replacement")
        end
      rescue error : IndexError
        puts error.message
      end
      CRYSTAL
    run_managed_source(source).should eq("cleanup\nreplacement\n")
  end

  it "returns from an inline method before yield and resumes its caller" do
    source = <<-'CRYSTAL'
      def choose(skip : Bool, &) : Int32
        return 3 if skip
        yield
        4
      ensure
        puts "cleanup"
      end

      def caller : Int32
        puts choose(true) { puts "yielded" }
        5
      end

      puts caller
      CRYSTAL
    run_managed_source(source).should eq("cleanup\n3\n5\n")
  end

  it "returns from an inline method after yield and resumes its caller" do
    source = <<-'CRYSTAL'
      def choose(&) : Int32
        yield
        return 6
      ensure
        puts "cleanup"
      end

      def caller : Int32
        puts choose { puts "yielded" }
        7
      end

      puts caller
      CRYSTAL
    run_managed_source(source).should eq("yielded\ncleanup\n6\n7\n")
  end

  it "delivers next to the yield expression before leaving the method" do
    source = <<-'CRYSTAL'
      def twice(& : Int32 -> Int32) : Int32
        puts yield 1
        yield 2
      ensure
        puts "method"
      end

      answer = twice do |position|
        begin
          next position + 10
        ensure
          puts "block"
        end
      end
      puts answer
      CRYSTAL
    run_managed_source(source).should eq("block\n11\nblock\nmethod\n12\n")
  end

  it "delivers break to the yielding call after both ensures" do
    source = <<-'CRYSTAL'
      def visit_one(&) : Int32
        yield
        0
      ensure
        puts "method"
      end

      answer = visit_one do
        begin
          break 42
        ensure
          puts "block"
        end
      end
      puts answer
      CRYSTAL
    run_managed_source(source).should eq("block\nmethod\n42\n")
  end

  it "keeps the native diagnostic for next in a proc literal" do
    expect_raises(ManagedCompilationError, /^Error: invalid next$/m) do
      compile_refusal("callback = -> { next 1 }\nputs callback.call")
    end
  end

  it "returns next from a captured block and resumes the capturing method" do
    source = <<-'CRYSTAL'
      def evaluate(&callback : Int32 -> Int32) : Int32
        callback.call(4) + 1
      ensure
        puts "method"
      end

      answer = evaluate do |position|
        begin
          next position + 1
        ensure
          puts "block"
        end
      end
      puts answer
      CRYSTAL
    run_managed_source(source).should eq("block\nmethod\n6\n")
  end

  it "returns from the outer method inside two nested blocks" do
    source = <<-'CRYSTAL'
      def around(label : String, &)
        yield
      ensure
        puts label
      end

      def answer : Int32
        around("outer") do
          around("inner") do
            return 9
          end
        end
        0
      ensure
        puts "caller"
      end

      puts answer
      CRYSTAL
    run_managed_source(source).should eq("inner\nouter\ncaller\n9\n")
  end

  it "keeps the enclosing ensure active across loop and block exits" do
    source = <<-'CRYSTAL'
      def around(&)
        yield
        puts "after yield"
      end

      begin
        around do
          position = 0
          while position < 3
            position += 1
            next if position == 1
            break if position == 2
            puts "continued"
          end
          puts position
          next
        end
        puts "after call"
      ensure
        puts "outer"
      end
      CRYSTAL
    run_managed_source(source).should eq("2\nafter yield\nafter call\nouter\n")
  end

  it "evaluates a break value once before the ensure changes its source" do
    source = <<-'CRYSTAL'
      def trace(position : Int32) : Int32
        puts "value"
        position
      end

      position = 8
      answer = while true
        begin
          break trace(position)
        ensure
          position = 9
          puts "cleanup"
        end
      end
      puts answer
      puts position
      CRYSTAL
    run_managed_source(source).should eq("value\ncleanup\n8\n9\n")
  end

  it "produces nil on loop exhaustion and a boxed scalar on break" do
    source = <<-'CRYSTAL'
      def search(stop : Bool) : Nil
        position = 0
        answer = while position < 2
          position += 1
          break position if stop
        end
        if answer
          puts answer
        else
          puts "nil"
        end
      end

      search(false)
      search(true)
      CRYSTAL
    run_managed_source(source).should eq("nil\n1\n")
  end

  it "isolates a nested handler inside cleanup from the suspended return" do
    source = <<-'CRYSTAL'
      def answer : Int32
        return 7
      ensure
        begin
          raise "inner"
        rescue error
          puts error.message
        ensure
          puts "nested"
        end
        puts "outer"
      end

      puts answer
      CRYSTAL
    run_managed_source(source).should eq("inner\nnested\nouter\n7\n")
  end

  it "propagates an unmatched exception after exactly one cleanup" do
    source = <<-'CRYSTAL'
      begin
        begin
          raise IndexError.new("index")
        rescue KeyError
          puts "wrong handler"
        ensure
          puts "cleanup"
        end
      rescue error : IndexError
        puts error.message
      end
      CRYSTAL
    run_managed_source(source).should eq("cleanup\nindex\n")
  end

  it "preserves class, message and object identity through rethrow" do
    source = <<-'CRYSTAL'
      class Failure < Exception
        def mark : Nil
          @message = "marked"
        end
      end

      original = Failure.new("original")
      begin
        begin
          raise original
        rescue error : Failure
          puts error.message
          raise error
        ensure
          puts "cleanup"
        end
      rescue caught : Failure
        puts caught.message
        caught.mark
      end
      puts original.message
      CRYSTAL
    run_managed_source(source).should eq("original\ncleanup\noriginal\nmarked\n")
  end

  it "gives a handler with no returning arms the surrounding scalar type" do
    source = <<-'CRYSTAL'
      def choose(first : Bool) : Int32
        if first
          begin
            raise "error"
          rescue
            return 7
          ensure
            puts "cleanup"
          end
        else
          8
        end
      end

      puts choose(true)
      puts choose(false)
      CRYSTAL
    run_managed_source(source).should eq("cleanup\n7\n8\n")
  end

  it "uses the value of else or rescue and discards the body's unrelated type" do
    source = <<-'CRYSTAL'
      def choose(first : Bool) : Int32
        begin
          raise "error" if first
          "ignored"
        rescue
          3
        else
          4
        ensure
          puts "cleanup"
        end
      end

      puts choose(false)
      puts choose(true)
      CRYSTAL
    run_managed_source(source).should eq("cleanup\n4\ncleanup\n3\n")
  end

  it "selects next, break and normal completion through the same handler" do
    source = <<-'CRYSTAL'
      position = 0
      while position < 4
        begin
          position += 1
          next if position == 1
          break if position == 3
          puts "body"
        ensure
          puts position
        end
      end
      puts "done"
      CRYSTAL
    run_managed_source(source).should eq("1\nbody\n2\n3\ndone\n")
  end
end

describe "WasmGC mixed union results" do
  before_each { require_wasm_gc_tools }

  it "reads the selected local after cleanup and leaves the other local alone" do
    source = <<-'CRYSTAL'
      def number(present : Bool) : Int32?
        present ? 7 : nil
      end

      def show(value : Int32?) : Nil
        if value
          puts value
        else
          puts "nil"
        end
      end
      def read(left : Bool, present : Bool) : Int32?
        first = number(present)
        second = number(present)
        begin
          return left ? first : second
        ensure
          first = nil
          second = 8
        end
      end
      show(read(true,true))
      show(read(false,true))
      CRYSTAL
    expected = "nil\n8\n"
    run_managed_source(source).should eq(expected)
    run_managed_source(source, release: true).should eq(expected)
  end

  it "keeps the same-member replacement through both cleanups" do
    source = <<-'CRYSTAL'
      def number(present : Bool) : Int32?
        present ? 7 : nil
      end

      def show(value : Int32?) : Nil
        if value
          puts value
        else
          puts "nil"
        end
      end
      def read(present : Bool) : Int32?
        value = number(present)
        begin
          begin
            return value
          ensure
            value = nil
          end
        ensure
          value = 9
        end
      end
      show(read(true))
      CRYSTAL
    expected = "9\n"
    run_managed_source(source).should eq(expected)
    run_managed_source(source, release: true).should eq(expected)
  end

  it "keeps a direct field live when cleanup changes its member" do
    source = <<-'CRYSTAL'
      class Shelf
        def initialize(@n : Int32 | String)
        end
        def take : Int32 | String
          return @n
        ensure
          @n = "new"
        end
      end
      puts Shelf.new(1).take.is_a?(String)
      CRYSTAL
    expected = "true\n"
    run_managed_source(source).should eq(expected)
    run_managed_source(source, release: true).should eq(expected)
  end

  it "retains an inlined getter's receiver until the final transfer" do
    source = <<-'CRYSTAL'
      def number(present : Bool) : Int32?
        present ? 7 : nil
      end

      def show(value : Int32?) : Nil
        if value
          puts value
        else
          puts "nil"
        end
      end
      class Reading
        def initialize(@value : Int32?)
        end
        def value : Int32?
          @value
        end
        def clear : Nil
          @value = nil
        end
      end
      def read(item : Reading) : Int32?
        return item.value
      ensure
        item.clear
      end
      show(read(Reading.new(7)))
      CRYSTAL
    expected = "nil\n"
    run_managed_source(source).should eq(expected)
    run_managed_source(source, release: true).should eq(expected)
  end

  it "reads a changed struct union after normal completion" do
    source = <<-'CRYSTAL'
      struct Tag
        def initialize(@v : Int32)
        end
      end
      def pick(flag : Bool) : Tag | Int32
        value = flag ? Tag.new(7) : 8
        value
      ensure
        value = 3
      end
      puts pick(true).is_a?(Tag)
      CRYSTAL
    expected = "false\n"
    run_managed_source(source).should eq(expected)
    run_managed_source(source, release: true).should eq(expected)
  end

  it "reloads the result of a rescue after cleanup" do
    source = <<-'CRYSTAL'
      def pick(flag : Bool) : Int32?
        n = flag ? 7 : nil
        begin
          raise "stop"
        rescue
          n
        ensure
          n = nil
        end
      end
      puts pick(true).nil?
      CRYSTAL
    expected = "true\n"
    run_managed_source(source).should eq(expected)
    run_managed_source(source, release: true).should eq(expected)
  end

  it "reloads a captured value after a proc clears its cell" do
    source = <<-'CRYSTAL'
      def pick(flag : Bool) : Int32?
        n = flag ? 7 : nil
        clear = -> { n = nil }
        return n
      ensure
        clear.call if clear
      end
      puts pick(true).nil?
      CRYSTAL
    expected = "true\n"
    run_managed_source(source).should eq(expected)
    run_managed_source(source, release: true).should eq(expected)
  end

  it "reads a break result after an assignment to the same union member" do
    source = <<-'CRYSTAL'
      v = "a" == "a" ? 1 : "s"
      result = while true
        begin
          break v
        ensure
          v = 8
        end
      end
      puts result if result.is_a?(Int32)
      CRYSTAL
    expected = "8\n"
    run_managed_source(source).should eq(expected)
    run_managed_source(source, release: true).should eq(expected)
  end

  it "reads a block next result after its cleanup" do
    source = <<-'CRYSTAL'
      def hand(&)
        yield
      end
      v = "a" == "a" ? 1 : "s"
      result = hand do
        begin
          next v
        ensure
          v = 8
        end
      end
      puts result if result.is_a?(Int32)
      CRYSTAL
    expected = "8\n"
    run_managed_source(source).should eq(expected)
    run_managed_source(source, release: true).should eq(expected)
  end

  it "keeps a nullable reference as an immediate value" do
    source = <<-'CRYSTAL'
      def read(present : Bool) : String?
        value = present ? "hello" : nil
        begin
          return value
        ensure
          value = nil
        end
      end
      puts read(true).nil?
      CRYSTAL
    expected = "false\n"
    run_managed_source(source).should eq(expected)
    run_managed_source(source, release: true).should eq(expected)
  end

  describe "#fallthrough_type" do
    it "enters a method before its narrowed result becomes unreachable" do
      source = <<-'CRYSTAL'
        def report(error : Exception) : Nil
          if error.is_a?(ArgumentError)
            puts "ArgumentError"
            return
          end
          puts "Exception"
          puts error.message
        end
        report(ArgumentError.new("arg"))
        CRYSTAL
      {false, true}.each do |release|
        run_managed_source(source, release: release).should eq("ArgumentError\n")
      end
    end

    it "uses an expanded type test for both the live fallback and a direct return" do
      source = <<-'CRYSTAL'
        def report(error : Exception) : Nil
          {% for child in Exception.subclasses %}
            if error.is_a?({{child}})
              puts {{child.stringify}}
              return
            end
          {% end %}
          puts "Exception"
          puts error.message
        end
        begin
          raise Exception.new("kept")
        rescue error : Exception
          report(error)
        end
        report(ArgumentError.new("kept"))

        CRYSTAL
      {false, true}.each do |release|
        run_managed_source(source, release: release).should eq("Exception\nkept\nArgumentError\n")
      end
    end

    it "returns the computed integer before a dead call can supply a value" do
      source = <<-'CRYSTAL'
        def increment(number : Int32) : Int32
          return number + 9 if number.is_a?(Int32)
          number + 17
        end
        puts increment(1)
        CRYSTAL
      {false, true}.each do |release|
        run_managed_source(source, release: release).should eq("10\n")
      end
    end

    it "keeps an ordinary Nil distinct from an excluded argument" do
      source = <<-'CRYSTAL'
        def emit(value : Int32) : Nil
          puts "entered"
          return if value.is_a?(Int32)
          puts value
        end

        def ordinary : Nil
          puts "ordinary"
          1
        end

        def receive(value : Nil) : Nil
          puts "nil"
        end

        receive(emit(3))
        receive(ordinary)
        CRYSTAL
      {false, true}.each do |release|
        run_managed_source(source, release: release).should eq("entered\nnil\nordinary\nnil\n")
      end
    end

    it "delivers the method result or the block break to the caller" do
      source = <<-'CRYSTAL'
        def choose(number : Int32, & : -> Nil) : Int32
          yield
          return number if number.is_a?(Int32)
          number + 1
        end
        def pick(stop : Bool) : Nil
          result = choose(7) do
            break "stopped" if stop
          end
          if result.is_a?(Int32)
            puts "number"
            puts result
          else
            puts "text"
            puts result
          end
        end
        pick(false)
        pick(true)
        CRYSTAL
      {false, true}.each do |release|
        run_managed_source(source, release: release).should eq("number\n7\ntext\nstopped\n")
      end
    end

    it "distinguishes block next from a return to the enclosing method" do
      source = <<-'CRYSTAL'
        def once(& : -> Nil) : Nil
          yield
          puts "resumed"
        end

        def step(number : Int32, stop : Bool) : Nil
          once do
            puts number
            if stop
              return if number.is_a?(Int32)
              puts number
            end
            next if number.is_a?(Int32)
            puts number
          end
          puts "done"
        end

        step(1, false)
        step(2, true)
        puts "end"
        CRYSTAL
      {false, true}.each do |release|
        run_managed_source(source, release: release).should eq("1\nresumed\ndone\n2\nend\n")
      end
    end

    it "returns to a proc caller after the last reachable write" do
      source = <<-'CRYSTAL'
        emit = ->(input : Int32) do
          puts input
          return if input.is_a?(Int32)
          puts input
        end
        emit.call(7)
        puts "done"
        CRYSTAL
      {false, true}.each do |release|
        run_managed_source(source, release: release).should eq("7\ndone\n")
      end
    end

    context "at the boundary" do
      it "uses the selected if and case arms while retaining a live fallback" do
        source = <<-'CRYSTAL'
          def by_branch(value : Int32, active : Bool) : Nil
            if active
              return if value.is_a?(Int32)
              puts value
            end
            puts "after if"
          end

          def by_case(value : Int32, active : Bool) : Int32
            case
            when active
              return value + 1 if value.is_a?(Int32)
              value + 2
            else
              value
            end
          end

          by_branch(1, true)
          by_branch(1, false)
          puts by_case(4, true)
          puts by_case(4, false)
          CRYSTAL
        {false, true}.each do |release|
          run_managed_source(source, release: release).should eq("after if\n5\n4\n")
        end
      end

      it "retains the next and break targets across loop iterations" do
        source = <<-'CRYSTAL'
          def walk(number : Int32) : Nil
            first = true
            while true
              if first
                first = false
                puts "next"
                next if number.is_a?(Int32)
                puts number
              end
              puts "break"
              break if number.is_a?(Int32)
              puts number
            end
            puts "done"
          end
          walk(4)
          CRYSTAL
        {false, true}.each do |release|
          run_managed_source(source, release: release).should eq("next\nbreak\ndone\n")
        end
      end

      it "runs an ensure once before delivering an early integer result" do
        source = <<-'CRYSTAL'
          def read_value(number : Int32) : Int32
            puts "before"
            return 7 if number.is_a?(Int32)
            number + 2
          ensure
            puts "after"
          end
          puts read_value(1)
          CRYSTAL
        {false, true}.each do |release|
          run_managed_source(source, release: release).should eq("before\nafter\n7\n")
        end
      end

      it "keeps a rescued value reachable beside a branch that returns" do
        source = <<-'CRYSTAL'
          def show(value : Int32, fail_first : Bool) : Nil
            raise ArgumentError.new("rescued") if fail_first
            puts "before"
            return if value.is_a?(Int32)
            puts value
          rescue error : ArgumentError
            puts error.message
          ensure
            puts "after"
          end
          show(4, false)
          show(5, true)
          CRYSTAL
        {false, true}.each do |release|
          run_managed_source(source, release: release).should eq("before\nafter\nrescued\nafter\n")
        end
      end

      it "lets a raising ensure replace the saved return" do
        source = <<-'CRYSTAL'
          def read_value(number : Int32) : Int32
            return 7 if number.is_a?(Int32)
            number
          ensure
            raise ArgumentError.new("replaced")
          end
          begin
            puts read_value(1)
          rescue error : ArgumentError
            puts error.message
          end
          CRYSTAL
        {false, true}.each do |release|
          run_managed_source(source, release: release).should eq("replaced\n")
        end
      end

      it "keeps the live fallthrough when a condition is false" do
        source = <<-'CRYSTAL'
          def choose(value : Int32) : Nil
            if value > 0
              puts value
              return
            end
            puts "tail"
          end
          choose(3)
          choose(0)
          CRYSTAL
        {false, true}.each do |release|
          run_managed_source(source, release: release).should eq("3\ntail\n")
        end
      end

      it "copies only the live struct result of a conditional" do
        source = <<-'CRYSTAL'
          struct Cell
            def initialize(@number : Int32)
            end

            def number : Int32
              @number
            end

            def replace : Nil
              @number = 8
            end
          end

          def copy_cell(value : Int32, stop : Bool) : Cell
            original = Cell.new(3)
            copied = if stop
                       return Cell.new(7) if value.is_a?(Int32)
                       Cell.new(value)
                     else
                       original
                     end
            copied.replace
            puts original.number
            copied
          end

          puts copy_cell(4, true).number
          puts copy_cell(4, false).number
          CRYSTAL
        {false, true}.each do |release|
          run_managed_source(source, release: release).should eq("7\n3\n8\n")
        end
      end
    end

    context "just past the boundary" do
      it "refuses a missing method, missing required value and invalid proc exit at the source" do
        {false, true}.each do |release|
          error = expect_raises(ManagedCompilationError, /refusal\.cr:1:1\b/) do
            compile_refusal("return", release: release)
          end
          (error.message || "").lines.last.should eq("Error: can't return from top level")

          error = expect_raises(ManagedCompilationError, /refusal\.cr:1:12\b/) do
            compile_refusal("def read : Int32\n  return\nend\nputs read", release: release)
          end
          (error.message || "").lines.last.should eq("Error: method ::read must return Int32 but it is returning Nil")

          error = expect_raises(ManagedCompilationError, /refusal\.cr:4:5\b/) do
            compile_refusal(<<-'CRYSTAL', release: release)
              emit = ->(value : Int32) do
                if value.is_a?(Int32)
                  puts "branch"
                  next
                end
                puts "tail"
              end
              emit.call(1)
              CRYSTAL
          end
          (error.message || "").lines.last.should eq("Error: invalid next")
        end
      end
    end
  end
end
