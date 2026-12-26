require "../../spec_helper"

describe Crystal::MetaVar do
  describe "#closure_in?" do
    it "reserves a slot for a captured Nil value" do
      program = Crystal::Program.new
      result = Crystal::MetaVar.new("result", program.nil)
      result.context = program
      result.mark_as_closured
      result.closure_in?(program).should be_true
    end

    context "at the boundary of a captured value" do
      it "reserves a slot only in the owning context after capture" do
        program = Crystal::Program.new
        listener = Crystal::MetaVar.new("listener", program.uint8)
        listener.context = program
        listener.closure_in?(program).should be_false

        listener.mark_as_closured
        listener.closure_in?(program).should be_true
        listener.closure_in?(nil).should be_false
      end
    end

    context "just past the boundary when assignment never returns" do
      it "keeps the capture but omits its storage" do
        program = Crystal::Program.new
        listener = Crystal::MetaVar.new("listener", program.no_return)
        listener.context = program
        listener.mark_as_closured
        listener.closured?.should be_true
        listener.closure_in?(program).should be_false
      end
    end
  end
end

describe Crystal::CodeGenVisitor do
  describe "#closured_vars" do
    it "keeps a getter's captured local per instance (#634)" do
      run(<<-'CRYSTAL').to_b.should be_true
        require "prelude"

        class Counter
          getter tick : Proc(Int32) = begin
            current = 0
            -> { current += 1 }
          end
        end

        current = 9
        first = Counter.new
        initial = first.tick.call
        second = Counter.new
        initial == 1 && second.tick.call == 1 && first.tick.call == 2 && current == 9
        CRYSTAL
    end

    it "gives independent slots to two inherited fields with the same local name" do
      run(<<-'CRYSTAL').to_b.should be_true
        class Parent
          @first : Proc(UInt8) = begin
            count = 0_u8
            -> { count = count &+ 1_u8 }
          end
          @second : Proc(UInt8) = begin
            count = 30_u8
            -> { count = count &+ 2_u8 }
          end

          def first : UInt8
            @first.call
          end

          def second : UInt8
            @second.call
          end
        end

        class Child < Parent
        end

        child = Child.new
        child.first == 1_u8 && child.second == 32_u8 &&
          child.first == 2_u8 && child.second == 34_u8 && Child.new.first == 1_u8
        CRYSTAL
    end

    it "keeps one class variable closure across two callers" do
      run(<<-'CRYSTAL').to_b.should be_true
        class Counter
          @@next_number : Proc(UInt8) = begin
            count = 0_u8
            -> { count = count &+ 1_u8 }
          end

          def self.first : UInt8
            @@next_number.call
          end

          def self.second : UInt8
            @@next_number.call
          end
        end

        Counter.first == 1_u8 && Counter.second == 2_u8
        CRYSTAL
    end

    context "at the boundary" do
      it "captures a scalar by reading it from a struct initializer" do
        run(<<-'CRYSTAL').to_b.should be_true
          struct Reading
            @read : Proc(UInt8) = begin
              value = 255_u8
              -> { value }
            end

            def read : UInt8
              @read.call
            end
          end

          snapshot = Reading.new
          snapshot.read == 255_u8 && snapshot.read == 255_u8
          CRYSTAL
      end

      it "preserves separate states for generic owners and a default without captures" do
        run(<<-'CRYSTAL').to_b.should be_true
          require "prelude"

          class Counter(T)
            @next_number : Proc(UInt8) = begin
              current = 0_u8
              -> { current = current &+ 1_u8 }
            end
            @constant : Proc(UInt8) = -> { 1_u8 }

            def tick : UInt8
              @next_number.call
            end

            def constant : UInt8
              @constant.call
            end
          end

          first = Counter(UInt8).new
          second = Counter(UInt8).new
          other = Counter(UInt16).new
          first.tick == 1_u8 && second.tick == 1_u8 && other.tick == 1_u8 &&
            first.tick == 2_u8 && first.constant == 1_u8 && first.constant == 1_u8
          CRYSTAL
      end
    end

    context "just past the boundary" do
      it "keeps a captured initializer local out of the method scope" do
        source = <<-'CRYSTAL'
          class Counter
            @tick : Proc(UInt8) = begin
              current = 0_u8
              -> { current = current &+ 1_u8 }
            end

            def read : UInt8
              current
            end
          end

          Counter.new.read
          CRYSTAL
        expect_raises(Crystal::TypeException, /undefined local variable or method 'current' for Counter/) do
          semantic(source, inject_primitives: true)
        end
      end
    end
  end

  describe "#run_instance_vars_initializers_non_recursive" do
    it "allocates a field closure from a block while retaining the caller's local" do
      run(<<-'CRYSTAL').to_b.should be_true
        require "prelude"

        class Counter
          getter tick : Proc(UInt8) = begin
            count = 0_u8
            -> { count += 1_u8 }
          end
        end

        def total_after_allocation : UInt8
          total = 1_u8
          increment = -> { total += 1_u8 }
          [1_u8].each do
            increment.call
            counter = Counter.allocate
            counter.tick.call
            total += counter.tick.call
          end
          total
        end

        total_after_allocation == 4_u8
        CRYSTAL
    end

    context "at the boundary" do
      it "allocates a field closure beside a proc that captures self" do
        run(<<-'CRYSTAL').to_b.should be_true
          require "prelude"

          class Counter
            getter tick : Proc(UInt8) = begin
              count = 0_u8
              -> { count += 1_u8 }
            end
          end

          class Owner
            @value = 7_u8

            def check : Bool
              increment = -> { @value += 1_u8 }
              increment.call
              counter = Counter.allocate
              counter.tick.call == 1_u8 && counter.tick.call == 2_u8 && @value == 8_u8
            end
          end

          Owner.new.check
          CRYSTAL
      end

      it "advances a mutable struct getter independently of another owner and a read-only field" do
        run(<<-'CRYSTAL').to_b.should be_true
          require "prelude"

          struct Counter
            getter tick : Proc(UInt8) = begin
              count = 0_u8
              -> { count += 1_u8 }
            end

            @read : Proc(UInt8) = begin
              count = 0_u8
              -> { count }
            end

            def read : UInt8
              @read.call
            end
          end

          first = Counter.new
          second = Counter.new
          first.tick.call == 1_u8 && first.tick.call == 2_u8 &&
            second.tick.call == 1_u8 && first.read == 0_u8 && first.read == 0_u8
          CRYSTAL
      end
    end

    context "just past the boundary" do
      it "keeps the allocating caller's local outside the field initializer" do
        source = <<-'CRYSTAL'
          class Reader
            @read : Proc(UInt8) = -> { caller_only }
          end

          def build : Reader
            caller_only = 4_u8
            copy = -> { caller_only }
            copy.call
            Reader.new
          end

          build
          CRYSTAL
        expect_raises(Crystal::TypeException, /undefined local variable or method 'caller_only'/) do
          semantic(source, inject_primitives: true)
        end
      end
    end
  end

  describe "#create_initialize_class_var_function" do
    it "initializes a shared field on its first read inside a capturing block" do
      run(<<-'CRYSTAL').to_b.should be_true
        require "prelude"

        class Counter
          def self.start : UInt8
            total = 100_u8
            increment = -> { total += 1_u8 }
            [1_u8].each do
              increment.call
              total += @@tick.call
            end
            total
          end

          FIRST = start
          @@tick : Proc(UInt8) = begin
            count = 0_u8
            -> { count += 1_u8 }
          end

          def self.tick : UInt8
            @@tick.call
          end
        end

        Counter::FIRST == 102_u8 && Counter.tick == 2_u8 && Counter.tick == 3_u8
        CRYSTAL
    end

    context "at the boundary" do
      it "initializes a shared field beside a proc that captures self" do
        run(<<-'CRYSTAL').to_b.should be_true
          require "prelude"

          class Counter
            @value = 7_u8

            def start : UInt8
              increment = -> { @value += 1_u8 }
              increment.call + @@tick.call
            end

            FIRST = new.start
            @@tick : Proc(UInt8) = begin
              count = 0_u8
              -> { count += 1_u8 }
            end

            def self.tick : UInt8
              @@tick.call
            end
          end

          Counter::FIRST == 9_u8 && Counter.tick == 2_u8 && Counter.tick == 3_u8
          CRYSTAL
      end

      it "initializes a shared field inside a proc with its own captured total" do
        run(<<-'CRYSTAL').to_b.should be_true
          require "prelude"

          class Counter
            def self.start : UInt8
              total = 100_u8
              increment = -> {
                total += @@tick.call
                total
              }
              increment.call
            end

            FIRST = start
            @@tick : Proc(UInt8) = begin
              count = 0_u8
              -> { count += 1_u8 }
            end

            def self.tick : UInt8
              @@tick.call
            end
          end

          Counter::FIRST == 101_u8 && Counter.tick == 2_u8 && Counter.tick == 3_u8
          CRYSTAL
      end

      it "builds a list during boot using two calls to a shared counter" do
        run(<<-'CRYSTAL').to_b.should be_true
          require "prelude"

          class Jobs
            BOOT = load("j")
            @@counter : Proc(UInt8) = begin
              count = 0_u8
              -> { count += 1_u8 }
            end

            def self.load(prefix : String) : Array(String)
              list_of_names = [] of String
              append = ->(label : String) { list_of_names << label }
              2.times { append.call "#{prefix}#{@@counter.call}" }
              list_of_names
            end
          end

          Jobs::BOOT == ["j1", "j2"]
          CRYSTAL
      end
    end

    context "just past the boundary" do
      it "keeps the first reader's local outside a shared initializer" do
        source = <<-'CRYSTAL'
          class Reader
            def self.start : UInt8
              caller_only = 4_u8
              copy = -> { caller_only }
              copy.call
              @@read.call
            end

            FIRST = start
            @@read : Proc(UInt8) = -> { caller_only }
          end

          Reader::FIRST
          CRYSTAL
        expect_raises(Crystal::TypeException, /undefined local variable or method 'caller_only'/) do
          semantic(source, inject_primitives: true)
        end
      end
    end
  end

  describe "#create_initialize_const_function" do
    it "initializes a forward constant from a capturing block and keeps the next read" do
      run(<<-'CRYSTAL').to_b.should be_true
        require "prelude"

        class Counter
          def self.start : UInt8
            total = 100_u8
            increment = -> { total += 1_u8 }
            [1_u8].each do
              increment.call
              total += TICK.call
            end
            total
          end

          FIRST = start
          TICK = begin
            count = 0_u8
            -> { count += 1_u8 }
          end
        end

        Counter::FIRST == 102_u8 && Counter::TICK.call == 2_u8
        CRYSTAL
    end

    context "at the boundary" do
      it "keeps separate mutable captures in top-level and nested constants" do
        run(<<-'CRYSTAL').to_b.should be_true
          NEXT_COUNT = begin
            count = 0_u8
            -> { count = count &+ 1_u8 }
          end

          class Counter
            NEXT_COUNT = begin
              count = 3_u8
              -> { count = count &+ 1_u8 }
            end
          end

          NEXT_COUNT.call == 1_u8 && NEXT_COUNT.call == 2_u8 &&
            Counter::NEXT_COUNT.call == 4_u8 && Counter::NEXT_COUNT.call == 5_u8
          CRYSTAL
      end
    end

    context "just past the boundary" do
      it "keeps the first reader's local outside a constant initializer" do
        source = <<-'CRYSTAL'
          class Reader
            def self.start : UInt8
              caller_only = 4_u8
              copy = -> { caller_only }
              copy.call
              READ.call
            end

            FIRST = start
            READ = -> { caller_only }
          end

          Reader::FIRST
          CRYSTAL
        expect_raises(Crystal::TypeException, /undefined local variable or method 'caller_only'/) do
          semantic(source, inject_primitives: true)
        end
      end
    end
  end

  describe "#initialize_no_init_flag_const" do
    it "reads the startup argument count through a proc with a local capture" do
      run(<<-'CRYSTAL').to_b.should be_true
        original = ARGC_UNSAFE
        same_count = -> { original == ARGC_UNSAFE }
        same_count.call && same_count.call
        CRYSTAL
    end

    context "at the boundary" do
      it "keeps the startup count as a direct load with no reader for unused arguments" do
        ir = codegen("ARGC_UNSAFE", single_module: true).to_s
        ir.should contain("ARGC_UNSAFE")
        ir.should_not contain("~ARGC_UNSAFE:const_read")
        ir.should_not contain("ARGV_UNSAFE")
      end
    end

    context "just past the boundary" do
      it "rejects an absent startup constant at its use" do
        expect_raises(Crystal::TypeException, /undefined constant MISSING_ARGC/) do
          semantic("MISSING_ARGC", inject_primitives: true)
        end
      end
    end
  end

  describe "#alloca_non_closured_vars" do
    it "allocates only the uncaptured initializer local on the stack" do
      ir = codegen(<<-'CRYSTAL', single_module: true).to_s
        class Sample
          @read : Proc(UInt8) = begin
            local_step = 2_u8
            saved_count = local_step
            -> { saved_count }
          end

          def read : UInt8
            @read.call
          end
        end

        Sample.new.read
        CRYSTAL
      ir.should contain("%local_step = alloca i8")
      ir.should_not contain("%saved_count = alloca i8")
    end

    context "at the boundary" do
      it "keeps the local of a plain default separate from the caller's captured local" do
        run(<<-'CRYSTAL').to_b.should be_true
          class Sample
            @step : UInt8 = begin
              current = 7_u8
              current
            end

            def step : UInt8
              @step
            end
          end

          current = 0_u8
          increment = -> { current = current &+ 1_u8 }
          increment.call == 1_u8 && Sample.new.step == 7_u8 && increment.call == 2_u8
          CRYSTAL
      end
    end

    context "just past the boundary" do
      it "keeps an ordinary local out of the next field initializer" do
        source = <<-'CRYSTAL'
          class Sample
            @first : UInt8 = begin
              local_step = 7_u8
              local_step
            end
            @second : UInt8 = local_step
          end
          Sample.new
          CRYSTAL
        expect_raises(Crystal::TypeException, /read before assignment to local variable 'local_step'/) do
          semantic(source, inject_primitives: true)
        end
      end
    end
  end
end

describe "Code gen: closure" do
  it "only captures a value when the factory returns (#147)" do
    run(<<-CRYSTAL).to_b.should be_true
      require "prelude"

      class Server
        getter calls = 0_u8

        def build_listener : UInt8
          17_u8
        end

        def register(&handler : -> UInt8) : UInt8
          @calls += 1_u8
          handler.call
        end

        def start : UInt8
          listener = build_listener
          register { listener }
        end

        def start_directly : UInt8
          listener = build_listener
          listener
        end
      end

      class StoppedServer < Server
        def build_listener : UInt8
          raise "stopped"
        end
      end

      running = Server.new
      stopped = StoppedServer.new
      direct = begin
        stopped.start_directly
      rescue ex
        ex.message
      end
      captured = begin
        stopped.start
      rescue ex
        ex.message
      end
      direct == "stopped" && captured == "stopped" && stopped.calls == 0_u8 &&
        running.start == 17_u8 && running.calls == 1_u8
      CRYSTAL
  end

  it "codegens simple closure at global scope" do
    run(<<-CRYSTAL).to_i.should eq(1)
      a = 1
      foo = ->{ a }
      foo.call
      CRYSTAL
  end

  it "codegens simple closure in function" do
    run(<<-CRYSTAL).to_i.should eq(1)
      def foo
        a = 1
        ->{ a }
      end

      foo.call
      CRYSTAL
  end

  it "codegens simple closure in function with argument" do
    run(<<-CRYSTAL).to_i.should eq(1)
      def foo(a)
        ->{ a }
      end

      foo(1).call
      CRYSTAL
  end

  it "codegens simple closure in block" do
    run(<<-CRYSTAL).to_i.should eq(1)
      def foo
        yield
      end

      f = foo do
        x = 1
        -> { x }
      end

      f.call
      CRYSTAL
  end

  it "codegens closured nested in block" do
    run(<<-CRYSTAL).to_i.should eq(3)
      def foo
        yield
      end

      a = 1
      f = foo do
        b = 2
        -> { a &+ b }
      end
      f.call
      CRYSTAL
  end

  it "codegens closured nested in block with a call with a closure with same names" do
    run(<<-CRYSTAL).to_i.should eq(4)
      def foo
        a = 3
        f = -> { a }
        yield f.call
      end

      a = 1
      f = foo do |x|
        -> { a &+ x }
      end
      f.call
      CRYSTAL
  end

  it "codegens closure with block that declares same var" do
    run(<<-CRYSTAL).to_i.should eq(3)
      def foo
        a = 1
        yield a
      end

      f = foo do |x|
        a = 2
        -> { a &+ x }
      end
      f.call
      CRYSTAL
  end

  it "codegens closure with def that has an if" do
    run(<<-CRYSTAL).to_i.should eq(2)
      def foo
        yield 1 if 1
        yield 2
      end

      f = foo do |x|
        -> { x }
      end
      f.call
      CRYSTAL
  end

  it "codegens multiple nested blocks" do
    run(<<-CRYSTAL).to_i.should eq(9)
      def foo
        yield 1
        yield 2
        yield 3
      end

      a = 1
      f = foo do |x|
        b = 1
        foo do |y|
          c = 1
          -> { a &+ b &+ c &+ x &+ y }
        end
      end
      f.call
      CRYSTAL
  end

  it "codegens closure with nested context without new closured vars" do
    run(<<-CRYSTAL).to_i.should eq(1)
      def foo
        yield
      end

      a = 1
      f = foo do
        -> { a }
      end
      f.call
      CRYSTAL
  end

  it "codegens closure with nested context without new closured vars" do
    run(<<-CRYSTAL).to_i.should eq(2)
      def foo
        yield
      end

      def bar
        yield
      end

      a = 1
      f = foo do
        b = 1
        bar do
          -> { a &+ b }
        end
      end
      f.call
      CRYSTAL
  end

  it "codegens closure with nested context without new closured vars but with block arg" do
    run(<<-CRYSTAL).to_i.should eq(2)
      def foo
        yield
      end

      def bar
        yield 3
      end

      a = 1
      f = foo do
        b = 1
        bar do |x|
          x
          -> { a &+ b }
        end
      end
      f.call
      CRYSTAL
  end

  it "unifies types of closured var" do
    run(<<-CRYSTAL).to_i.should eq(2)
      a = 1
      f = -> { a }
      a = 2.5
      f.call.to_i!
      CRYSTAL
  end

  it "codegens closure with block" do
    run(<<-CRYSTAL).to_i.should eq(1)
      def foo
        yield
      end

      a = 1
      ->{ foo { a } }.call
      CRYSTAL
  end

  it "codegens closure with self and var" do
    run(<<-CRYSTAL).to_i.should eq(3)
      class Foo
        def initialize(@x : Int32)
        end

        def foo
          a = 2
          ->{ self.x &+ a }
        end

        def x
          @x
        end
      end

      Foo.new(1).foo.call
      CRYSTAL
  end

  it "codegens closure with implicit self and var" do
    run(<<-CRYSTAL).to_i.should eq(3)
      class Foo
        def initialize(@x : Int32)
        end

        def foo
          a = 2
          ->{ x &+ a }
        end

        def x
          @x
        end
      end

      Foo.new(1).foo.call
      CRYSTAL
  end

  it "codegens closure with instance var and var" do
    run(<<-CRYSTAL).to_i.should eq(3)
      class Foo
        def initialize(@x : Int32)
        end

        def foo
          a = 2
          ->{ @x &+ a }
        end
      end

      Foo.new(1).foo.call
      CRYSTAL
  end

  it "codegens closure with instance var" do
    run(<<-CRYSTAL).to_i.should eq(1)
      class Foo
        def initialize(@x : Int32)
        end

        def foo
          ->{ @x }
        end
      end

      Foo.new(1).foo.call
      CRYSTAL
  end

  it "codegens closure with instance var and block" do
    run(<<-CRYSTAL).to_i.should eq(3)
      def bar
        yield
      end

      class Foo
        def initialize(@x : Int32)
        end

        def foo
          bar do
            a = 2
            ->{ @x &+ a }
          end
        end
      end

      Foo.new(1).foo.call
      CRYSTAL
  end

  it "codegen closure in instance method without self closured" do
    run(<<-CRYSTAL).to_i.should eq(1)
      class Foo
        def foo
          ->(a : Int32) { a }
        end
      end

      Foo.new.foo.call(1)
      CRYSTAL
  end

  it "codegens closure inside initialize inside block with self" do
    run(<<-CRYSTAL)
      def foo
        yield
      end

      class Foo
        def initialize
          -> { self }
        end
      end

      foo do
        Foo.new
      end
      CRYSTAL
  end

  it "doesn't free closure memory (bug)" do
    run(<<-CRYSTAL).to_i.should eq(1249975000_i64)
      require "prelude"

      def foo
        i = 0
        while i < 50_000
          yield i
          i += 1
        end
      end

      funcs = [] of -> Int32

      foo do |x|
        funcs.push(->{ x })
      end

      a = 0_i64
      funcs.each do |func|
        a += func.call
      end
      a
      CRYSTAL
  end

  it "codegens nested closure" do
    run(<<-CRYSTAL).to_i.should eq(1)
      a = 1
      ->{ ->{ a } }.call.call
      CRYSTAL
  end

  it "codegens super nested closure" do
    run(<<-CRYSTAL).to_i.should eq(1)
      a = 1
      ->{ ->{ -> { -> { a } } } }.call.call.call.call
      CRYSTAL
  end

  it "codegens nested closure with block (1)" do
    run(<<-CRYSTAL).to_i.should eq(1)
      def foo
        yield
      end

      a = 1
      ->{ foo { ->{ a } } }.call.call
      CRYSTAL
  end

  it "codegens nested closure with block (2)" do
    run(<<-CRYSTAL).to_i.should eq(1)
      def foo
        yield
      end

      a = 1
      ->{ ->{ foo { a } } }.call.call
      CRYSTAL
  end

  it "codegens nested closure with nested closured variable" do
    run(<<-CRYSTAL).to_i.should eq(3)
      a = 1
      ->{
        b = 2
        ->{ a &+ b }
      }.call.call
      CRYSTAL
  end

  it "codegens super nested closure with nested closured variable" do
    run(<<-CRYSTAL).to_i.should eq(10)
      def foo
        yield 4
      end

      a = 1
      ->{
        b = 2
        ->{
          -> {
            -> {
              c = 3
              foo do |d|
                -> {
                  a &+ b &+ c &+ d
                }
              end
            }
          }
        }
      }.call.call.call.call.call
      CRYSTAL
  end

  it "codegens proc literal with struct" do
    run(<<-CRYSTAL).to_i.should eq(2)
      struct Foo
        def initialize(@x : Int32)
        end

        def x
          @x
        end
      end

      f = ->(foo : Foo) { foo.x }

      obj = Foo.new(2)
      f.call(obj)
      CRYSTAL
  end

  it "codegens closure with struct" do
    run(<<-CRYSTAL).to_i.should eq(3)
      struct Foo
        def initialize(@x : Int32)
        end

        def x
          @x
        end
      end

      a = 1
      f = ->(foo : Foo) {
        foo.x &+ a
      }

      obj = Foo.new(2)
      f.call(obj)
      CRYSTAL
  end

  it "codegens closure with self and arguments" do
    run(<<-CRYSTAL).to_i.should eq(3)
      class Foo
        def initialize(@x : Int32)
        end

        def foo(x)
          @x &+ x
        end

        def bar
          ->foo(Int32)
        end
      end

      f = Foo.new(1).bar
      f.call(2)
      CRYSTAL
  end

  it "codegens nested closure that mentions var in both contexts" do
    run(<<-CRYSTAL).to_i.should eq(1)
      a = 1
      f = ->{
        a
        -> { a }
      }
      f.call.call
      CRYSTAL
  end

  it "transforms block to proc literal" do
    run(<<-CRYSTAL).to_i.should eq(2)
      def foo(&block : Int32 -> Int32)
        block.call(1)
      end

      a = 1
      foo do |x|
        x &+ a
      end
      CRYSTAL
  end

  it "transforms block to proc literal with free var" do
    run(<<-CRYSTAL).to_i.should eq(10)
      def foo(&block : Int32 -> U) forall U
        block
      end

      a = 1
      g = foo { |x| x &+ a }
      h = foo { |x| x.to_f + a }
      (g.call(3) + h.call(5)).to_i!
      CRYSTAL
  end

  it "allows passing block as proc literal to new and to initialize" do
    run(<<-CRYSTAL).to_i.should eq(2)
      class Foo
        def initialize(&block : Int32 -> Float64)
          @block = block
        end

        def block
          @block
        end
      end

      a = 1
      foo = Foo.new { |x| x.to_f! + a }
      foo.block.call(1).to_i!
      CRYSTAL
  end

  it "allows giving less block args when transforming block to proc literal" do
    run(<<-CRYSTAL).to_i.should eq(2)
      def foo(&block : Int32 -> U) forall U
        block.call(1)
      end

      a = 1
      v = foo do
        1.5 + a
      end
      v.to_i!
      CRYSTAL
  end

  it "allows passing proc literal to def that captures block with &" do
    run(<<-CRYSTAL).to_i.should eq(2)
      def foo(&block : Int32 -> Int32)
        block.call(1)
      end

      a = 1
      f = ->(x : Int32) { x &+ a }
      foo &f
      CRYSTAL
  end

  it "allows mixing yield and block.call" do
    run(<<-CRYSTAL).to_i.should eq(3)
      def foo(&block : Int32 ->)
        yield 1
        block.call 2
      end

      a = 0
      foo { |x| a &+= x }
      a
      CRYSTAL
  end

  it "closures struct self" do
    run(<<-CRYSTAL).to_i.should eq(1)
      struct Foo
        def initialize(@x : Int32)
        end

        def foo
          ->{ @x }
        end
      end

      Foo.new(1).foo.call
      CRYSTAL
  end

  it "doesn't form a closure if invoking class method" do
    run(<<-CRYSTAL).to_b.should be_false
      require "prelude"

      class Foo
        def self.foo
          ->{ bar }.closure?
        end

        def self.bar
        end
      end

      Foo.foo
      CRYSTAL
  end

  it "doesn't form a closure if invoking class method with self" do
    run(<<-CRYSTAL).to_b.should be_false
      require "prelude"

      class Foo
        def self.foo
          ->{ self.bar }.closure?
        end

        def self.bar
        end
      end

      Foo.foo
      CRYSTAL
  end

  it "captures block and accesses local variable (#2050)" do
    run(<<-CRYSTAL).to_i.should eq(1)
      require "prelude"

      def capture(&block)
        block
      end

      coco = 1
      capture do
        coco
      end
      coco
      CRYSTAL
  end

  it "codegens closured self in block (#3388)" do
    run(<<-CRYSTAL).to_i.should eq(42)
      class Foo
        def initialize(@x : Int32)
        end

        def x
          @x
        end

        def foo
          yield
          ->{ self }
        end
      end

      foo = Foo.new(42)
      foo2 = foo.foo { }
      foo2.call.x
      CRYSTAL
  end

  it "doesn't incorrectly consider local as closured (#4948)" do
    codegen(<<-CRYSTAL)
      arg = 1

      f1 = ->{
        # Here 'local' isn't to be confused with
        # the outer closured 'local'
        local = 1
        local &+ arg
      }

      arg = 2

      local = 4_i64
      f2 = ->{ local.to_i! }

      f1.call &+ f2.call
      CRYSTAL
  end

  it "ensures it can raise from the closure check" do
    expect_raises(Exception, "::raise must be of NoReturn return type!") do
      codegen(<<-CRYSTAL)
        def raise(m : String)
        end

        fun a(a : -> Int32)
        end

        value = 1
        p = ->{ value }
        a(p)
        CRYSTAL
    end
  end

  it "allows passing an external function along" do
    codegen(<<-CRYSTAL)
      require "prelude"


      lib LibA
        fun a(a : Void* -> Void*)
      end

      fun b(a : Void* -> Void*)
        LibA.a(a)
      end
      CRYSTAL
  end

  it "allows passing an external function along (2)" do
    codegen(<<-CRYSTAL)
      lib LibFoo
        struct S
          callback : ->
        end
      end

      s = LibFoo::S.new
      s.callback = nil
      CRYSTAL
  end

  it "uses atomic allocation for closure data if closured variables have no inner pointers" do
    run(<<-CRYSTAL, Nil)
      fun __crystal_malloc64(size : UInt64) : Void*
        Pointer(Void).new(0_u64)
      end

      struct Foo
        @a = 1.2
        @b = true
      end

      x = 0
      y = Foo.new
      -> { {x, y} }
      nil
      CRYSTAL
  end

  it "uses non-atomic allocation for closure data if closured variables contain inner pointers" do
    run(<<-CRYSTAL, Nil)
      fun __crystal_malloc_atomic64(size : UInt64) : Void*
        Pointer(Void).new(0_u64)
      end

      class Foo
        @x : Foo?

        def foo
          -> { @x }
        end
      end

      x = Foo.new
      -> { x }

      y = Pointer(Void).new(0_u64)
      -> { y }

      x.foo
      nil
      CRYSTAL
  end

  it "uses non-atomic allocation for nested closure data" do
    # nested closures always contain a pointer to their parent closures
    run(<<-CRYSTAL, Bool).should be_false
      module Closure
        @@atomic = uninitialized Int32

        def self.atomic
          pointerof(@@atomic).as(Void*)
        end
      end

      fun __crystal_malloc_atomic64(size : UInt64) : Void*
        Closure.atomic
      end

      struct Proc
        def closure_data
          func = self
          ptr = pointerof(func).as({Void*, Void*}*)
          ptr.value[1]
        end
      end

      x = 0
      fn = -> do
        y = 0
        -> { x &+ y }
      end

      fn.call.closure_data.address == Closure.atomic.address
      CRYSTAL
  end
end
