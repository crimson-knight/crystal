require "../../spec_helper"

describe "Codegen: class var" do
  it "codegens class var" do
    run(<<-CRYSTAL).to_i.should eq(1)
      class Foo
        @@foo = 1

        def self.foo
          @@foo
        end
      end

      Foo.foo
      CRYSTAL
  end

  it "codegens class var as nil" do
    run(<<-CRYSTAL).to_i.should eq(0)
      struct Nil; def to_i; 0; end; end

      class Foo
        @@foo = nil

        def self.foo
          @@foo
        end
      end

      Foo.foo.to_i
      CRYSTAL
  end

  it "codegens class var inside instance method" do
    run(<<-CRYSTAL).to_i.should eq(1)
      class Foo
        @@foo = 1

        def foo
          @@foo
        end
      end

      Foo.new.foo
      CRYSTAL
  end

  it "codegens class var as nil if assigned for the first time inside method" do
    run(<<-CRYSTAL).to_i.should eq(1)
      struct Nil; def to_i!; 0; end; end

      class Foo
        def self.foo
          @@foo = 1
          @@foo
        end
      end

      Foo.foo.to_i!
      CRYSTAL
  end

  it "codegens class var inside module" do
    run(<<-CRYSTAL).to_i.should eq(1)
      module Foo
        @@foo = 1

        def self.foo
          @@foo
        end
      end

      Foo.foo
      CRYSTAL
  end

  it "accesses class var from proc literal" do
    run(<<-CRYSTAL).to_i.should eq(1)
      class Foo
        @@a = 1

        def self.foo
          ->{ @@a }.call
        end
      end

      Foo.foo
      CRYSTAL
  end

  it "reads class var before initializing it (hoisting)" do
    run(<<-CRYSTAL).to_i.should eq(42)
      x = Foo.var

      class Foo
        @@var = 42

        def self.var
          @@var
        end
      end

      x
      CRYSTAL
  end

  it "uses var in class var initializer" do
    run(<<-CRYSTAL).to_i.should eq(6)
      class Foo
        @@var : Int32
        @@var = begin
          a = class_method
          a &+ 3
        end

        def self.var
          @@var
        end

        def self.class_method
          1 &+ 2
        end
      end

      Foo.var
      CRYSTAL
  end

  it "reads simple class var before another complex one" do
    run(<<-CRYSTAL).to_i.should eq(42)
      class Foo
        @@var2 : Int32
        @@var2 = @@var &+ 1

        @@var = 41

        def self.var2
          @@var2
        end
      end

      Foo.var2
      CRYSTAL
  end

  it "initializes class var of union with single type" do
    run(<<-CRYSTAL).to_i.should eq(42)
      class Foo
        @@var : Int32 | String
        @@var = 42

        def self.var
          @@var
        end
      end

      var = Foo.var
      if var.is_a?(Int32)
        var
      else
        0
      end
      CRYSTAL
  end

  it "initializes class var with array literal" do
    run(<<-CRYSTAL).to_i.should eq(3)
      require "prelude"

      class Foo
        @@var = [1, 2, 4]

        def self.var
          @@var
        end
      end

      Foo.var.size
      CRYSTAL
  end

  it "codegens second class var initializer" do
    run(<<-CRYSTAL).to_i.should eq(2)
      class Foo
        @@var = 1
        @@var = 2

        def self.var
          @@var
        end
      end

      Foo.var
      CRYSTAL
  end

  it "initializes dependent constant before class var" do
    run(<<-CRYSTAL).to_i.should eq(3)
      require "prelude"

      def foo
        a = 1
        b = 2
        a &+ b
      end

      CONST = foo()

      class Foo
        @@foo : Int32
        @@foo = CONST

        def self.foo
          @@foo
        end
      end

      Foo.foo
      CRYSTAL
  end

  it "declares and initializes" do
    run(<<-CRYSTAL).to_i.should eq(42)
      class Foo
        @@x : Int32 = 42

        def self.x
          @@x
        end
      end

      Foo.x
      CRYSTAL
  end

  it "doesn't use nilable type for initializer" do
    run(<<-CRYSTAL).to_i.should eq(42)
      class Foo
        @@foo : Int32?
        @@foo = 42

        @@bar : Int32?
        @@bar = @@foo

        def self.bar
          @@bar
        end
      end

      Foo.bar || 10
      CRYSTAL
  end

  it "codegens class var with begin and vars" do
    run(<<-CRYSTAL).to_i.should eq(3)
      class Foo
        @@foo : Int32
        @@foo = begin
          a = 1
          b = 2
          a &+ b
        end

        def self.foo
          @@foo
        end
      end

      Foo.foo
      CRYSTAL
  end

  it "codegens class var with type declaration begin and vars" do
    run(<<-CRYSTAL).to_i.should eq(3)
      class Foo
        @@foo : Int32 = begin
          a = 1
          b = 2
          a &+ b
        end

        def self.foo
          @@foo
        end
      end

      Foo.foo
      CRYSTAL
  end

  it "codegens class var with nilable reference type" do
    run(<<-CRYSTAL).to_string.should eq("hello")
      class Foo
        @@foo : String? = nil

        def self.foo
          @@foo ||= "hello"
        end
      end

      Foo.foo
      CRYSTAL
  end

  it "initializes class var the moment it reaches it" do
    run(<<-CRYSTAL).to_string.should eq("BAR")
      require "prelude"

      ENV["FOO"] = "BAR"

      class Foo
        @@x = ENV["FOO"]

        def self.x
          @@x
        end
      end

      w = Foo.x
      z = Foo.x
      z
      CRYSTAL
  end

  it "gets pointerof class var" do
    run(<<-CRYSTAL).to_i.should eq(10)
      z = Foo.foo

      class Foo
        @@foo = 10

        def self.foo
          pointerof(@@foo).value
        end
      end

      z
      CRYSTAL
  end

  it "gets pointerof class var complex constant" do
    run(<<-CRYSTAL).to_i.should eq(10)
      require "prelude"

      z = Foo.foo

      class Foo
        @@foo : Int32
        @@foo = begin
          a = 10
          a
        end

        def self.foo
          pointerof(@@foo).value
        end
      end

      z
      CRYSTAL
  end

  it "doesn't inherit class var value in subclass" do
    run(<<-CRYSTAL).to_i.should eq(1)
      class Foo
        @@var = 1

        def self.var
          @@var
        end

        def self.var=(@@var)
        end
      end

      class Bar < Foo
      end

      Foo.var = 2

      Bar.var
      CRYSTAL
  end

  it "doesn't inherit class var value in module" do
    run(<<-CRYSTAL).to_i.should eq(1)
      module Moo
        @@var = 1

        def var
          @@var
        end

        def self.var=(@@var)
        end
      end

      class Foo
        include Moo
      end

      Moo.var = 2

      Foo.new.var
      CRYSTAL
  end

  it "reads class var from virtual type" do
    run(<<-CRYSTAL).to_i.should eq(2)
      class Foo
        @@var = 1

        def self.var=(@@var)
        end

        def self.var
          @@var
        end

        def var
          @@var
        end
      end

      class Bar < Foo
      end

      Bar.var = 2

      ptr = Pointer(Foo).malloc(1_u64)
      ptr.value = Bar.new
      ptr.value.var
      CRYSTAL
  end

  it "reads class var from virtual type metaclass" do
    run(<<-CRYSTAL).to_i.should eq(2)
      class Foo
        @@var = 1

        def self.var=(@@var)
        end

        def self.var
          @@var
        end
      end

      class Bar < Foo
      end

      Bar.var = 2

      ptr = Pointer(Foo.class).malloc(1_u64)
      ptr.value = Bar
      ptr.value.var
      CRYSTAL
  end

  it "writes class var from virtual type" do
    run(<<-CRYSTAL).to_i.should eq(2)
      class Foo
        @@var = 1

        def self.var=(@@var)
        end

        def self.var
          @@var
        end

        def var=(@@var)
        end
      end

      class Bar < Foo
      end

      ptr = Pointer(Foo).malloc(1_u64)
      ptr.value = Bar.new
      ptr.value.var = 2

      Bar.var
      CRYSTAL
  end

  it "declares var as uninitialized and initializes it unsafely" do
    run(<<-CRYSTAL).to_i.should eq(10)
      class Foo
        @@x = uninitialized Int32
        @@x = Foo.bar

        def self.bar
          if 1 == 2
            @@x
          else
            10
          end
        end

        def self.x
          @@x
        end
      end

      Foo.x
      CRYSTAL
  end

  describe "pointerof a class var" do
    state_declarations = <<-CRYSTAL
      require "prelude"

      struct State
        def initialize(@a : Int32)
        end

        def a : Int32
          @a
        end
      end

      IDENTITY = State.new(1)
      CRYSTAL

    it "keeps a write made through the pointer" do
      run(<<-CRYSTAL).to_i.should eq(5)
        #{state_declarations}
        class Holder
          @@value = IDENTITY

          def self.pointer : Pointer(State)
            pointerof(@@value)
          end
        end

        Holder.pointer.value = State.new(5)
        Holder.pointer.value.a
        CRYSTAL
    end

    it "sees an assignment to the class var through the pointer" do
      run(<<-CRYSTAL).to_i.should eq(7)
        #{state_declarations}
        class Holder
          @@value = IDENTITY

          def self.pointer : Pointer(State)
            pointerof(@@value)
          end

          def self.value=(state : State)
            @@value = state
          end
        end

        Holder.pointer
        Holder.value = State.new(7)
        Holder.pointer.value.a
        CRYSTAL
    end

    it "keeps a write made through a pointer taken before any plain read" do
      run(<<-CRYSTAL).to_i.should eq(5)
        #{state_declarations}
        class Holder
          def self.pointer : Pointer(State)
            pointerof(@@value)
          end
        end

        Holder.pointer.value = State.new(5)

        class Holder
          @@value = IDENTITY

          def self.value : State
            @@value
          end
        end

        Holder.pointer
        Holder.value.a
        CRYSTAL
    end

    it "runs the initializer exactly once" do
      run(<<-CRYSTAL).to_i.should eq(1)
        #{state_declarations}
        class Counter
          @@count = 0

          def self.bump : Int32
            @@count &+= 1
          end

          def self.count : Int32
            @@count
          end
        end

        class Holder
          def self.pointer : Pointer(State)
            pointerof(@@value)
          end

          @@value = State.new(Counter.bump)
        end

        Holder.pointer
        Holder.pointer
        Counter.count
        CRYSTAL
    end

    it "keeps a write made through the pointer for a class var initialized from a constant" do
      run(<<-CRYSTAL).to_string.should eq("second")
        require "prelude"

        NAME = "first"

        class Holder
          @@name = NAME

          def self.pointer : Pointer(String)
            pointerof(@@name)
          end
        end

        Holder.pointer.value = "second"
        Holder.pointer.value
        CRYSTAL
    end

    it "keeps a write made through the pointer for a class var without an initializer" do
      run(<<-CRYSTAL).to_i.should eq(4)
        require "prelude"

        class Holder
          @@value : Int32?

          def self.pointer : Pointer(Int32?)
            pointerof(@@value)
          end

          def self.value=(value : Int32?)
            @@value = value
          end
        end

        Holder.pointer.value = 3
        Holder.value = 4
        Holder.pointer.value || 0
        CRYSTAL
    end

    it "runs the initializer once when several threads take the first pointer at the same time, under -Dpreview_mt" do
      run(<<-CRYSTAL, flags: ["preview_mt"]).to_string.should eq("1 5")
        #{state_declarations}
        class Counter
          @@count = Atomic(Int32).new(0)

          def self.bump : Int32
            @@count.add(1) &+ 1
          end

          def self.count : Int32
            @@count.get
          end
        end

        class Holder
          def self.pointer : Pointer(State)
            pointerof(@@value)
          end
        end

        # The threads take the first pointers before the declaration below
        # runs, so they race to start the initialization.
        threads = Array.new(4) { Thread.new { Holder.pointer.value.a } }

        class Holder
          @@value = State.new(Counter.bump)
        end

        threads.each(&.join)
        Holder.pointer.value = State.new(5)
        "\#{Counter.count} \#{Holder.pointer.value.a}"
        CRYSTAL
    end
  end

  describe "a class var initialized with a struct built from literals" do
    struct_declarations = <<-CRYSTAL
      struct Vec2
        def initialize(@x : Float32, @y : Float32)
        end

        def x : Float32
          @x
        end

        def y : Float32
          @y
        end

        ZERO = Vec2.new(0.0_f32, 0.0_f32)
        UNIT = Vec2.new(1.0_f32, 2.0_f32)
      end

      struct State
        @position : Vec2 = Vec2::ZERO
        @flags : UInt32 = 3_u32
        @spin : Vec2 = Vec2::ZERO

        def initialize
        end

        def initialize(@position : Vec2, @flags : UInt32)
        end

        def position : Vec2
          @position
        end

        def flags : UInt32
          @flags
        end

        def spin : Vec2
          @spin
        end
      end
      CRYSTAL

    it "is the global's static initializer, with no init function or flag" do
      ir = codegen(<<-CRYSTAL, single_module: true).to_s
        #{struct_declarations}
        class Holder
          @@unit = Vec2::UNIT
          @@pair = Vec2.new(3.0_f32, 4.0_f32)

          def self.unit_pointer : Pointer(Vec2)
            pointerof(@@unit)
          end

          def self.pair : Vec2
            @@pair
          end
        end

        Holder.unit_pointer.value.y
        Holder.pair.x
        CRYSTAL

      ir.should contain(%(@"Holder..unit" = internal global %Vec2 { float 1.000000e+00, float 2.000000e+00 }))
      ir.should contain(%(@"Holder..pair" = internal global %Vec2 { float 3.000000e+00, float 4.000000e+00 }))
      ir.should_not contain(%(Holder..unit:init))
      ir.should_not contain(%(Holder..pair:init))
      ir.should_not contain(%(Holder..unit:read))
    end

    it "is static data for a nested struct with instance var initializers, and for the argless new" do
      ir = codegen(<<-CRYSTAL, single_module: true).to_s
        #{struct_declarations}
        class Holder
          @@state = State.new(Vec2::UNIT, 7_u32)
          @@blank = State.new

          def self.state : State
            @@state
          end

          def self.blank : State
            @@blank
          end
        end

        Holder.state.flags &+ Holder.blank.flags
        CRYSTAL

      ir.should_not contain(%(Holder..state:init))
      ir.should_not contain(%(Holder..blank:init))
      ir.should match(/@"Holder\.\.state" = internal global %State \{ .*i32 7.*\}/)
      ir.should match(/@"Holder\.\.blank" = internal global %State \{ .*i32 3.*\}/)
    end

    it "keeps the init function when initialize runs other code" do
      ir = codegen(<<-CRYSTAL, single_module: true).to_s
        struct Counted
          def initialize(@x : Int32)
            @y = @x &+ 1
          end

          def y : Int32
            @y
          end
        end

        class Holder
          @@counted = Counted.new(1)

          def self.counted : Counted
            @@counted
          end
        end

        Holder.counted.y
        CRYSTAL

      ir.should contain(%(define internal void @"~Holder..counted:init"))
    end

    it "is static data for a struct whose initialize a macro wrote, which is parsed again after its body is let go" do
      with_tempfile("static_class_var_lazy_initialize") do |directory|
        Dir.mkdir_p(directory)
        compiler = create_spec_compiler
        compiler.prelude = "empty"
        compiler.stdout = IO::Memory.new
        compiler.cross_compile = true
        compiler.single_module = true
        compiler.emit_targets = Crystal::Compiler::EmitTarget::LLVM_IR
        source = Crystal::Compiler::Source.new("file0.cr", <<-CRYSTAL)
          require "primitives"

          {% begin %}
            struct Vec2
              def initialize(@x : Float32, @y : Float32)
              end

              def y : Float32
                @y
              end
            end
          {% end %}

          class Holder
            @@unit = Vec2.new(1.0_f32, 2.0_f32)

            def self.unit : Vec2
              @@unit
            end
          end

          Holder.unit.y
          CRYSTAL
        compiler.compile(source, File.join(directory, "program"))

        ir = Dir.glob(File.join(directory, "*.ll")).join { |path| File.read(path) }
        ir.should contain(%(@"Holder..unit" = internal global %Vec2 { float 1.000000e+00, float 2.000000e+00 }))
        ir.should_not contain(%(Holder..unit:init))
      end
    end

    it "runs an initialize that an included module brings, and keeps the init function" do
      run(<<-CRYSTAL).to_string.should eq("ran 42")
        require "prelude"

        module Loud
          def initialize
            @ran = true
            @x = 42
          end
        end

        struct S
          include Loud
          @x : Int32 = 1
          @ran : Bool = false

          def x : Int32
            @x
          end

          def ran? : Bool
            @ran
          end
        end

        class Holder
          @@v = S.new

          def self.v : S
            @@v
          end
        end

        "\#{Holder.v.ran? ? "ran" : "skipped"} \#{Holder.v.x}"
        CRYSTAL
    end

    {
      "an overridden self.new" => <<-CRYSTAL,
        struct Refused
          def initialize(@x : Int32)
          end

          def self.new(x : Int32) : Refused
            instance = Refused.allocate
            instance.initialize(x &+ 1)
            instance
          end
        end
        CRYSTAL
      "an initialize with a default argument" => <<-CRYSTAL,
        struct Refused
          def initialize(@x : Int32, @y : Int32 = Refused.default)
          end

          def self.default : Int32
            7
          end
        end
        CRYSTAL
      "a union-typed instance var" => <<-CRYSTAL,
        struct Refused
          def initialize(@x : Int32 | Float64)
          end
        end
        CRYSTAL
      "an initialize from a macro included hook" => <<-CRYSTAL,
        module Hooked
          macro included
            def initialize(x : Int32)
              @x = x &* 2
            end
          end
        end

        struct Refused
          include Hooked
          @x : Int32 = 0
        end
        CRYSTAL
      "an abstract parent struct" => <<-CRYSTAL,
        abstract struct Base
        end

        struct Refused < Base
          def initialize(@x : Int32)
          end
        end
        CRYSTAL
      "a generic struct" => <<-CRYSTAL,
        struct Refused(T)
          def initialize(@x : T)
          end
        end
        CRYSTAL
    }.each do |description, declaration|
      it "keeps the init function for #{description}" do
        constructor = description == "a generic struct" ? "Refused(Int32).new(1)" : "Refused.new(1)"
        ir = codegen(<<-CRYSTAL, single_module: true).to_s
          #{declaration}

          class Holder
            @@refused = #{constructor}

            def self.refused
              @@refused
            end
          end

          Holder.refused
          CRYSTAL

        ir.should contain(%(define internal void @"~Holder..refused:init"))
      end
    end

    it "reads the literal values, and keeps writes through a pointer and assignments" do
      run(<<-CRYSTAL).to_string.should eq("1.0 2.0 7 3 0.0|9.0 7|5.0")
        require "prelude"

        #{struct_declarations}
        class Holder
          @@unit = Vec2::UNIT
          @@state = State.new(Vec2::UNIT, 7_u32)
          @@blank = State.new

          def self.unit_pointer : Pointer(Vec2)
            pointerof(@@unit)
          end

          def self.unit=(unit : Vec2)
            @@unit = unit
          end

          def self.state : State
            @@state
          end

          def self.blank : State
            @@blank
          end
        end

        state = Holder.state
        first = "\#{Holder.unit_pointer.value.x} \#{state.position.y} \#{state.flags} \#{Holder.blank.flags} \#{Holder.blank.spin.x}"
        Holder.unit_pointer.value = Vec2.new(9.0_f32, 0.0_f32)
        second = "\#{Holder.unit_pointer.value.x} \#{Holder.state.flags}"
        Holder.unit = Vec2.new(5.0_f32, 0.0_f32)
        "\#{first}|\#{second}|\#{Holder.unit_pointer.value.x}"
        CRYSTAL
    end
  end

  it "doesn't crash with pointerof from another module" do
    run(<<-CRYSTAL).to_i.should eq(1)
      require "prelude"

      class Foo
        @@x : Int32?
        @@x = 1

        def self.x
          pointerof(@@x).value
        end
      end

      class Bar
        def self.bar
          Foo.x
        end
      end

      Bar.bar
      CRYSTAL
  end

  it "codegens generic class with class var" do
    run(<<-CRYSTAL).to_i.should eq(1 + 1 + 10 + 20)
      class Foo(T)
        @@bar = 1

        def bar
          @@bar
        end

        def bar=(@@bar)
        end
      end

      f1 = Foo(Int32).new
      f2 = Foo(String).new

      a = f1.bar
      b = f2.bar
      f1.bar = 10
      c = f2.bar
      f2.bar = 20
      d = f1.bar
      a &+ b &+ c &+ d
      CRYSTAL
  end

  it "inline initialization of simple class var" do
    mod = codegen(<<-CRYSTAL)
      class Foo
        @@x = 1
      end
      CRYSTAL

    mod.to_s.should_not contain("x:init")
  end

  it "doesn't error if class var shares name with const (#7865)" do
    run(<<-CRYSTAL).to_string.should eq("asdfgh")
      require "prelude"

      class Pattern
        @@A = "asdf"
        A = "\#{@@A}gh"
      end

      Pattern::A
      CRYSTAL
  end

  it "catch infinite loop in class var initializer" do
    run(<<-CRYSTAL).to_string.should eq("error: Recursion while initializing class variables and/or constants")
      require "prelude"

      module Crystal
        def self.main_user_code(argc : Int32, argv : UInt8**)
          LibCrystalMain.__crystal_main(argc, argv)
        rescue ex
          print "error: \#{ex.message}"
        end
      end

      class Foo
        @@x : Int32 = init

        def self.init
          @@x + 1
        end

        def self.x
          @@x
        end
      end

      nil
      CRYSTAL
  end

  it "runs class var side effects (#8862)" do
    run(<<-CRYSTAL).to_i.should eq(6)
      require "prelude"

      class Foo
        @@x = 0

        def self.set
          @@x = 3
        end

        def self.x
          @@x
        end
      end

      a = Hello.value

      class Hello
        @@value : Int32 = begin
          Foo.set
          1 &+ 2
        end

        def self.value
          @@value
        end
      end

      a &+ Foo.x
      CRYSTAL
  end
end
