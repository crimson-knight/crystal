require "./spec_helper"
require "digest/sha256"

describe "wasm32-gc refusals" do
  describe "Box(T)" do
    it "keeps a namespaced application's type separate from the native box" do
      require_wasm_gc_tools
      source = <<-'CRYSTAL'
        module Application
          class Box
            def initialize(@value : Int32)
            end
            def value : Int32
              @value
            end
          end
        end
        puts Application::Box.new(3).value
        CRYSTAL
      run_managed_source(source).should eq("3\n")
      run_managed_source(source, release: true).should eq("3\n")
    end

    context "at the boundary" do
      it "allows reopening the generic to declare an independent class method" do
        require_wasm_gc_tools
        source = "class Box(T)\n  def self.unit : Int32\n    4\n  end\nend\nputs Box(Int32).unit"
        run_managed_source(source).should eq("4\n")
      end
    end

    context "just past the boundary" do
      it "requires the native object field and refuses the pointer bridge" do
        source = "class Box\n  def initialize(@number : Int32)\n  end\nend\nBox.new(4)"
        {false, true}.each do |release|
          error = expect_raises(ManagedCompilationError, /refusal\.cr:2:7/) { compile_refusal(source, release: release) }
          (error.message || "").should contain("doesn't explicitly initialize instance variable '@object' of Box(T)")
        end
        expect_refusal(1, "the native Box(T) pointer bridge", "Box(Int32).new(1)")
      end
    end
  end

  describe "#spawn" do
    it "leaves an explicit method receiver in the program's control" do
      require_wasm_gc_tools
      source = <<-'CRYSTAL'
        class Factory
          def spawn(count : Int32) : Int32
            count + 1
          end
        end
        puts Factory.new.spawn(3)
        CRYSTAL
      run_managed_source(source).should eq("4\n")
    end

    context "at the boundary" do
      it "keeps the program's two-argument overload beside the scheduler declaration" do
        require_wasm_gc_tools
        source = "def spawn(left : Int32, right : Int32) : Int32\nleft + right\nend\nputs spawn(0, 1)"
        run_managed_source(source).should eq("1\n")
      end
    end

    context "just past the boundary" do
      it "refuses a scheduler block after a required file introduced an unrelated method" do
        with_required_file("other_methods", "def other_method : Nil\nend") do
          error = expect_raises(ManagedCompilationError, /refusal\.cr:2:/) do
            compile_refusal("require \"./other_methods\"\nspawn { puts 1 }")
          end
          (error.message || "").should contain("wasm32-gc does not support fibers (spawn)")
        end
      end
    end
  end

  describe "--emit" do
    it "rejects each emit kind before writing a module" do
      {"llvm-ir", "llvm-bc", "asm", "obj", "asm,obj"}.each do |kind|
        expect_raises(ManagedCompilationError, /wasm32-gc does not support --emit/) do
          compile_refusal(%(puts "ok"), emit: kind)
        end
      end
    end

    it "builds a runnable module without --emit" do
      require_wasm_gc_tools
      run_managed_source(%(puts "ok")).should eq("ok\n")
    end
  end

  describe ".check" do
    it "preserves source text that names unsupported constructs" do
      require_wasm_gc_tools
      line = "pointerof Pointer(String) Fiber.yield spawn LibC.puts"
      run_managed_source(%(puts "#{line}")).should eq("#{line}\n")
    end

    context "at the boundary" do
      it "permits a pointer to a scalar in an unused declaration" do
        require_wasm_gc_tools
        source = "def read_byte(value : Pointer(UInt8)) : Nil\nend\nputs \"ok\""
        run_managed_source(source).should eq("ok\n")
      end

      it "permits an unused library declaration" do
        require_wasm_gc_tools
        source = "lib Native\n  fun ping : Int32\nend\nputs \"ok\""
        run_managed_source(source).should eq("ok\n")
      end
    end

    context "just past the boundary" do
      it "identifies the managed pointee at its constructor" do
        error = expect_raises(ManagedCompilationError, /refusal\.cr:2:1/) do
          compile_refusal("puts \"before\"\nPointer(String).null")
        end
        (error.message || "").should contain("wasm32-gc does not support Pointer(String) to a managed object")
      end

      it "locates pointerof at the start of the address expression" do
        error = expect_raises(ManagedCompilationError, /refusal\.cr:2:1/) do
          compile_refusal("value = 42\npointerof(value)")
        end
        (error.message || "").should contain("wasm32-gc does not support pointerof")
      end

      it "locates the lib call at the method token" do
        error = expect_raises(ManagedCompilationError, /refusal\.cr:4:8/) do
          compile_refusal("lib Native\n  fun ping : Int32\nend\nNative.ping")
        end
        (error.message || "").should contain("wasm32-gc does not support lib calls (Native.ping)")
      end

      it "reports a fiber entry point even with the minimal prelude" do
        error = expect_raises(ManagedCompilationError, /refusal\.cr:2:7/) do
          compile_refusal("puts \"before\"\nFiber.yield")
        end
        (error.message || "").should contain("wasm32-gc does not support fibers (Fiber.yield)")
      end
    end
  end

  describe "#visit" do
    it "locates the read of a nonliteral constant" do
      error = expect_raises(ManagedCompilationError, /refusal\.cr:2:/) do
        compile_refusal("VALUE = 1 + 2\nputs VALUE")
      end
      (error.message || "").should contain("wasm32-gc does not support nonliteral constants")
    end

    it "locates executable code inside a type declaration" do
      error = expect_raises(ManagedCompilationError, /refusal\.cr:2:/) do
        compile_refusal("class Example\n  puts 1\nend")
      end
      (error.message || "").should contain("wasm32-gc does not support executable type bodies")
    end

    it "rejects an unsupported conversion at the call" do
      error = expect_raises(ManagedCompilationError, /refusal\.cr:1:/) do
        compile_refusal("puts 1.5.to_i32")
      end
      (error.message || "").should contain("wasm32-gc does not support conversion from Float64 to Int32")
    end

    it "refuses a value of each type without a layout" do
      {"StaticArray(Int32, 4)", "Pointer(UInt8)", "Tuple(Int32, String)", "NamedTuple(left: Int32)"}.each do |type|
        expect_refusal(4, "values of type #{type}", "class Holder\n  @value : #{type}?\nend\nHolder.new")
      end
      expect_refusal(5, "values of type Color", <<-CRYSTAL)
        class Holder
          def initialize(@color : Color)
          end
        end
        Holder.new(Color::Red)
        enum Color
          Red
        end
        CRYSTAL
    end

    it "refuses each expression without a lowering by name" do
      {
        "enum Color\n  Red\nend"          => "EnumDef",
        "{1, \"a\"}"                      => "TupleLiteral",
        "{left: 1}"                       => "NamedTupleLiteral",
        "puts :left == :right"            => "SymbolLiteral",
        "value = typeof(1)"               => "TypeOf",
        "value = uninitialized Int32"     => "UninitializedVar",
        "puts (1 || \"a\").as(Int32) + 1" => "Cast",
      }.each do |source, construct|
        expect_refusal(1, "Crystal::#{construct}", source)
      end
    end

    it "refuses a class used as a module that it extends" do
      expect_refusal(10, "using Cat.class as Loud", <<-CRYSTAL)
        module Loud
        end
        class Cat
          extend Loud
        end
        class Holder
          def initialize(@pet : Loud)
          end
        end
        Holder.new(Cat)
        CRYSTAL
    end

    it "refuses an address and a library behind a macro or an alias" do
      expect_refusal(5, "pointerof", "macro address(name)\n  pointerof({{name}})\nend\ncount = 1\naddress(count)")
      library = "lib Native\n  fun ping : Int32\nend\n"
      expect_refusal(7, "Native as a value", "#{library}macro ping\n  Native.ping\nend\nping")
      expect_refusal(5, "Other as a value", "#{library}alias Other = Native\nOther.ping")
    end

    it "refuses statements in type bodies and class variables" do
      expect_refusal(2, "assignments in type bodies", "class Counter\n  count = 3\nend")
      expect_refusal(2, "assignments in type bodies", "class Counter\n  @@count = 0\nend")
      expect_refusal(2, "field initializers in type bodies", "class Counter\n  @count : Int32 = 3\nend\nCounter.new")
      expect_refusal(4, "assignment to Crystal::ClassVar", <<-CRYSTAL)
        class Counter
          @@count : Int32?
          def self.fill : Nil
            @@count = 3
          end
        end
        Counter.fill
        CRYSTAL
    end

    it "refuses a scoped yield and splat block parameters at the yield" do
      expect_refusal(2, "scoped yield", "def build(&) : Nil\n  with \"text\" yield\nend\nbuild { puts \"x\" }")
      expect_refusal(2, "splat block parameters", "def build(&) : Nil\n  yield 1, 2\nend\nbuild { |*list| puts \"x\" }")
    end

    it "refuses primitives, operators and functions without a lowering" do
      expect_refusal(4, "lib call twice", "fun twice(count : Int32) : Int32\n  count * 2\nend\nputs twice(2)")
      {
        "puts \"a\".object_id"    => "primitive object_id",
        "puts 7 & 2"              => "operator &",
        "puts 7 + 2_i64"          => "Int32 + Int64",
        "puts 7.unsafe_div(2_u8)" => "Int32 unsafe_div UInt8",
      }.each do |source, construct|
        expect_refusal(1, construct, source)
      end
      expect_refusal(5, "Symbol operator ==", <<-CRYSTAL)
        class Holder
          @name : Symbol?
          def left? : Bool
            name = @name
            name ? name == name : false
          end
        end
        puts Holder.new.left?
        CRYSTAL
    end

    it "locates a field initializer moved out of the class body by cleanup" do
      error = expect_raises(ManagedCompilationError, /refusal\.cr:2:/) do
        compile_refusal("class Example\n  @count = 23\n  def count : Int32\n    @count\n  end\nend\nputs Example.new.count")
      end
      (error.message || "").should contain("wasm32-gc does not support field initializers in type bodies")
    end

    it "leaves ordinary calls intact" do
      require_wasm_gc_tools
      run_managed_source(%(puts "ready")).should eq("ready\n")
    end

    context "at the boundary" do
      it "runs the program's own spawn method and Fiber class" do
        require_wasm_gc_tools
        source = <<-'CRYSTAL'
          class Fiber
            def self.label(count : Int32) : Int32
              count + 1
            end
          end
          class Nest
            def spawn(count : Int32) : Nil
              puts count
            end
            def fill : Nil
              spawn(3)
            end
          end
          puts Fiber.label(1)
          Nest.new.fill
          CRYSTAL
        run_managed_source(source).should eq("2\n3\n")
      end

      it "runs a type whose name only the native library declares otherwise" do
        require_wasm_gc_tools
        source = "struct Fiber\n  def self.label : String\n    \"own\"\n  end\nend\nputs Fiber.label"
        run_managed_source(source, native_difference: "The native standard library declares Fiber as a class").should eq("own\n")
      end

      it "runs a top-level spawn method like a native build" do
        require_wasm_gc_tools
        source = "def spawn(count : Int32, step : Int32) : Nil\n  puts count + step\nend\nspawn(2, 3)"
        run_managed_source(source).should eq("5\n")
      end

      it "runs names that a required file declares" do
        require_wasm_gc_tools
        own_names = <<-'CRYSTAL'
          class Fiber
            def self.label(count : Int32) : Int32
              count + 1
            end
          end
          def spawn(count : Int32, step : Int32) : Nil
            puts count + step
          end
          CRYSTAL
        with_required_file("own_names", own_names) do
          run_managed_source("require \"./own_names\"\nputs Fiber.label(1)\nspawn(2, 3)").should eq("2\n5\n")
        end
      end

      it "gives the native size of a scalar" do
        require_wasm_gc_tools
        source = "puts sizeof(Bool)\nputs sizeof(Char)\nputs sizeof(Int64)\nputs alignof(UInt16)\nputs sizeof(UInt64)\nputs alignof(Int64)\nputs alignof(UInt64)"
        run_managed_source(source).should eq("1\n4\n8\n2\n8\n8\n8\n")
      end

      it "distinguishes a method named spawn from bare spawn" do
        require_wasm_gc_tools
        source = "class Factory\n  def spawn : Nil\n  end\nend\nputs \"ok\""
        run_managed_source(source).should eq("ok\n")
      end
    end

    context "just past the boundary" do
      it "detects a spawn block" do
        {"spawn { puts \"later\" }", "spawn { }", "spawn { 1 }", "spawn { raise \"early\" }", "spawn(name: \"name\") { 3 }"}.each do |call|
          error = expect_raises(ManagedCompilationError, /refusal\.cr:1:1/) { compile_refusal(call) }
          (error.message || "").should contain("wasm32-gc does not support fibers (spawn)")
        end
      end

      it "refuses size and alignment for the next integer width after 64 bits" do
        {"Int128", "UInt128"}.each do |name|
          {"sizeof", "alignof"}.each do |operation|
            expect_refusal(1_u8, "the memory layout of #{name}", "puts #{operation}(#{name})")
          end
        end
      end

      it "refuses calls that the native library's macros take from a method of the program" do
        {
          "spawn"  => "fibers (spawn)",
          "record" => "the record macro",
          "p!"     => "the p! macro",
          "pp!"    => "the pp! macro",
        }.each do |identifier, construct|
          error = expect_raises(ManagedCompilationError, /refusal\.cr:4:1/) do
            compile_refusal("def #{identifier}(count : Int32) : Nil\n  puts count\nend\n#{identifier}(2)")
          end
          (error.message || "").should contain("wasm32-gc does not support #{construct}")
        end
      end

      it "refuses the debugger macro" do
        expect_refusal(1, "the debugger macro", "debugger")
      end

      it "names the fiber of a program that requires another file" do
        with_required_file("own_empty", "") do
          expect_refusal(2, "fibers (spawn)", "require \"./own_empty\"\nspawn { puts 1 }")
          error = expect_raises(ManagedCompilationError, /refusal\.cr:2:1/) do
            compile_refusal("require \"./own_empty\"\nFiber.yield")
          end
          (error.message || "").should contain("undefined constant Fiber")
        end
      end

      it "recognizes a managed class declared after its use" do
        error = expect_raises(ManagedCompilationError, /refusal\.cr:1:1/) do
          compile_refusal("Pointer(View).null\nclass View\nend")
        end
        (error.message || "").should contain("wasm32-gc does not support Pointer(View) to a managed object")
      end

      it "reports the original alias at the pointer site" do
        error = expect_raises(ManagedCompilationError, /refusal\.cr:2:1/) do
          compile_refusal("alias Label = String\nPointer(Label).null")
        end
        (error.message || "").should contain("wasm32-gc does not support Pointer(Label) to a managed object")
      end

      it "refuses the size of an object, which differs from a 64-bit native build" do
        error = expect_raises(ManagedCompilationError, /refusal\.cr:2:6/) do
          compile_refusal("puts sizeof(Int64)\nputs sizeof(String)")
        end
        (error.message || "").should contain("wasm32-gc does not support the memory layout of String")
      end

      it "refuses the size, the alignment and a field offset of an object" do
        source = "class Holder\n  @count : Int32?\nend\n"
        {"instance_sizeof(Holder)", "instance_alignof(Holder)", "offsetof(Holder, @count)"}.each do |expression|
          expect_refusal(4, "the memory layout of objects", "#{source}puts #{expression}")
        end
      end

      it "leaves a missing opening parenthesis to the parser" do
        error = expect_raises(ManagedCompilationError, /refusal\.cr:1:/) do
          compile_refusal("pointerof")
        end
        (error.message || "").should contain("expecting token '('")
      end
    end
  end
end

describe "WasmGC resolved queries" do
  before_each { require_wasm_gc_tools }

  describe ".check_layout" do
    it "reports fields on a program-defined Buffer before binary validation" do
      source = <<-'CRYSTAL'
        class Buffer(T)
          def initialize(@item : T)
          end
          def item : T
            @item
          end
        end
        puts Buffer(String).new("a").item
        CRYSTAL
      expect_refusal(8, "user fields on the managed Buffer type", source)
    end

    it "admits an alias to an actual scalar despite the local spelling" do
      source = <<-'CRYSTAL'
        module Item
          alias UInt8 = UInt32
          def self.show : Nil
            puts sizeof(UInt8)
          end
        end
        Item.show
        CRYSTAL
      expected = "4\n"
      run_managed_source(source).should eq(expected)
      run_managed_source(source, release: true).should eq(expected)
    end

    context "at the boundary" do
      it "resolves expanded layout requests at both ends of the scalar widths" do
        source = <<-'CRYSTAL'
          macro width(type)
            sizeof({{type}})
          end
          puts width(UInt8)
          puts width(Float64)
          puts alignof(UInt32)
          CRYSTAL
        expected = "1\n8\n4\n"
        run_managed_source(source).should eq(expected)
        run_managed_source(source, release: true).should eq(expected)
      end
    end

    context "just past the boundary" do
      it "refuses a local alias shadowing a scalar and a class with a scalar name" do
        {"sizeof", "alignof"}.each do |operation|
          source = "module Local\n  alias UInt8 = String\n  def self.width\n    #{operation}(UInt8)\n  end\nend\nLocal.width"
          error = expect_raises(ManagedCompilationError, /refusal\.cr:4:/) { compile_refusal(source) }
          (error.message || "").should contain("wasm32-gc does not support the memory layout of String")
        end
        expect_refusal(4, "the memory layout of Catalog::Int32", "class Catalog\n  class Int32\n  end\n  def self.width; sizeof(Int32); end\nend\nCatalog.width")
      end

      it "checks macro expansions before a target size or offset becomes a literal" do
        {"sizeof(String)", "alignof(String)", "instance_sizeof(String)", "instance_alignof(String)", "offsetof(String, @bytes)"}.each do |query|
          source = "macro inspect_layout\n  #{query}\nend\nputs inspect_layout"
          expect_refusal(4, "the memory layout of", source)
        end
      end
    end
  end

  describe ".check_query" do
    it "checks the inherited names against a fresh native prelude and its pinned digest" do
      shipped = File.read("src/compiler/crystal/codegen_wasm_gc/native_methods.tsv")
      shipped.lines.first.should eq("# generated by scripts/wasm-gc-native-methods.cr v2")
      Digest::SHA256.hexdigest(shipped).should eq("e9b8b1e1123f41a32888c276874ac83fdf8349d923a0030a0a7ee459624f3f7e")
      output = IO::Memory.new
      diagnostics = IO::Memory.new
      status = Process.run("bin/crystal", ["run", "--no-color", "--no-debug", "scripts/wasm-gc-native-methods.cr"], output: output, error: diagnostics)
      raise "Generating native methods failed: #{diagnostics}" unless status.success?
      generated = output.to_s.lines.uniq!.sort!.join("\n") + "\n"
      generated.should eq(shipped)
    end

    it "recognizes a method supplied by the program and a missing neighbor" do
      source = <<-'CRYSTAL'
        class Local
          def marker : Int32
            1
          end
        end
        puts Local.new.responds_to?(:marker)
        puts Local.new.responds_to?(:absent)
        CRYSTAL
      expected = "true\nfalse\n"
      run_managed_source(source).should eq(expected)
      run_managed_source(source, release: true).should eq(expected)
    end

    context "at the boundary" do
      it "allows inherited names supplied by the program and genuinely absent neighbors" do
        source = <<-'CRYSTAL'
          module Named
            def to_s : String
              "label"
            end
          end
          class Label
            include Named
          end
          puts Label.new.responds_to?(:to_s)
          puts Label.new.responds_to?(:unknown_label)
          puts {{Label.has_method?(:to_s)}}
          puts {{Label.has_method?(:unknown_label)}}
          CRYSTAL
        expected = "true\nfalse\ntrue\nfalse\n"
        run_managed_source(source).should eq(expected)
        run_managed_source(source, release: true).should eq(expected)
      end

      it "recognizes call on a proc in a mixed receiver" do
        source = <<-'CRYSTAL'
          def pick : Proc(Nil) | String
            -> { 1 }
          end
          puts pick.responds_to?(:call)
          CRYSTAL
        expected = "true\n"
        run_managed_source(source).should eq(expected)
        run_managed_source(source, release: true).should eq(expected)
      end

      it "keeps an application's own builder and helper names distinct from library declarations" do
        source = <<-'CRYSTAL'
          module Project
            class Builder
              def from_buffer : String
                "ready"
              end
            end
          end
          puts Project::Builder.new.responds_to?(:from_buffer)
          puts Project::Builder.new.responds_to?(:capacity)
          puts {{Project::Builder.has_method?(:from_buffer)}}
          puts {{Project::Builder.has_method?(:bytesize)}}
          CRYSTAL
        expected = "true\nfalse\ntrue\nfalse\n"
        run_managed_source(source).should eq(expected)
        run_managed_source(source, release: true).should eq(expected)
      end
    end

    context "just past the boundary" do
      it "limits the bytesize exception to receivers with a proven answer" do
        expect_refusal(1, "responds_to?(:bytesize)", "puts 'a'.responds_to?(:bytesize)")
        expect_refusal(1, "responds_to?(:bytesize)", "puts String::Builder.new.responds_to?(:bytesize)")
        expect_refusal(1, "has_method?(:bytesize)", "puts {{Char.has_method?(:bytesize)}}")
        expect_refusal(2, "has_method?(:bytesize)", "alias Data = Slice(UInt8)\nputs {{Data.has_method?(:bytesize)}}")
      end

      it "checks ancestors, included generic modules and class methods on specialized types" do
        expect_refusal(3, "responds_to?(:capacity)", "class Output < String::Builder\nend\nputs Output.new.responds_to?(:capacity)")
        expect_refusal(1, "responds_to?(:build)", "puts Array(Int32).responds_to?(:build)")
        expect_refusal(1, "has_method?(:first)", "puts {{Array.has_method?(:first)}}")
        expect_refusal(7, "has_method?(:map)", <<-'CRYSTAL')
          class Names
            include Enumerable(String)
            def each(& : String ->) : Nil
              yield "name"
            end
          end
          puts {{Names.has_method?(:map)}}
          CRYSTAL
      end

      it "asks a generic module about its own methods even when an includer supplies the name" do
        source = <<-'CRYSTAL'
          class Bag
            include Enumerable(Int32)
            def each(& : Int32 ->) : Nil
              yield 1
            end
            def map : Int32
              1
            end
          end
          puts {{Enumerable(Int32).has_method?(:map)}}
          CRYSTAL
        {false, true}.each do |release|
          error = expect_raises(ManagedCompilationError, /refusal\.cr:10:26/) do
            compile_refusal(source, release: release)
          end
          (error.message || "").should contain("does not support has_method?(:map) on Enumerable(Int32)")
        end
      end

      it "checks inherited metaclass names and predefined modules before folding either query" do
        {
          {"Point.responds_to?(:unsafe_construct)", "responds_to?(:unsafe_construct) on Point.class"},
          {"{{Point.class.has_method?(:unsafe_construct)}}", "has_method?(:unsafe_construct) on Point.class"},
          {"GC.responds_to?(:collect)", "responds_to?(:collect) on GC:Module"},
          {"Crystal.responds_to?(:main)", "responds_to?(:main) on Crystal:Module"},
          {"{{Regex.has_method?(:finalize)}}", "has_method?(:finalize) on Regex"},
          {"{{Char.has_method?(:bytesize)}}", "has_method?(:bytesize) on Char"},
        }.each do |expression, reason|
          source = "class Point\nend\nputs #{expression}"
          {false, true}.each do |release|
            error = expect_raises(ManagedCompilationError, /refusal\.cr:3:/) do
              compile_refusal(source, release: release)
            end
            (error.message || "").should contain("wasm32-gc does not support #{reason}")
          end
        end
      end

      it "applies the ordinary finalizer check to user expressions inside constructors" do
        source = <<-'CRYSTAL'
          class Point
            def initialize(@count : Int32 = 1)
              puts "x".responds_to?(:finalize)
            end
          end
          Point.new
          CRYSTAL
        expect_refusal(3, "responds_to?(:finalize) on String", source)
      end

      it "rejects answers based on managed-only class and private helper names" do
        expect_refusal(1, "responds_to?(:from_buffer)", "puts String.responds_to?(:from_buffer)")
        expect_refusal(1, "has_method?(:position_of)", "puts {{Array(Int32).has_method?(:position_of)}}")
        expect_refusal(1, "has_method?(:key_index)", "puts {{Hash(String, Int32).has_method?(:key_index)}}")
        error = expect_raises(ManagedCompilationError, /refusal\.cr:1:/) do
          compile_refusal("puts {{String::Builder.has_method?(:capacity)}}", release: true)
        end
        (error.message || "").should contain("wasm32-gc does not support has_method?(:capacity) on String::Builder")
      end

      it "refuses inherited names on user classes, structs, exceptions and class objects" do
        expect_refusal(3, "responds_to?(:to_s)", "class Point\nend\nputs Point.new.responds_to?(:to_s)")
        expect_refusal(3, "responds_to?(:hash)", "struct Point\nend\nputs Point.new.responds_to?(:hash)")
        expect_refusal(3, "responds_to?(:same?)", "class Point(T)\nend\nputs Point(Int32).new.responds_to?(:same?)")
        expect_refusal(3, "responds_to?(:name)", "class Point\nend\nputs Point.responds_to?(:name)")
        expect_refusal(3, "responds_to?(:cause)", "class Failed < Exception\nend\nputs Failed.new(\"bad\").responds_to?(:cause)")
      end

      it "refuses missing inherited methods through a module or a class family" do
        expect_refusal(7, "responds_to?(:inspect)", <<-'CRYSTAL')
          module Named
          end
          class Entry
            include Named
          end
          def visible(value : Named) : Bool
            value.responds_to?(:inspect)
          end
          puts visible(Entry.new)
          CRYSTAL
        expect_refusal(6, "responds_to?(:dup)", <<-'CRYSTAL')
          class Root
          end
          class Leaf < Root
          end
          value = "a" == "b" ? Root.new : Leaf.new
          puts value.responds_to?(:dup)
          CRYSTAL
      end

      it "refuses a prelude-dependent compile-time method query before either arm expands" do
        expect_refusal(3, "has_method?(:to_s)", <<-'CRYSTAL')
          class Entry
          end
          {% if Entry.has_method?(:to_s) %}
            puts "yes"
          {% else %}
            puts "no"
          {% end %}
          CRYSTAL
        expect_refusal(1, "has_method?(:upcase)", "puts {{String.has_method?(:upcase)}}")
      end

      it "refuses an unproven method query before constant folding" do
        failure = expect_raises(ManagedCompilationError, /refusal\.cr:1:/) do
          compile_refusal(%q(puts "a".responds_to?(:upcase)))
        end
        (failure.message || "").should contain("wasm32-gc does not support responds_to?(:upcase) on String")
        expect_refusal(1, "responds_to?(:wasm_bytes)", %q(puts "a".responds_to?(:wasm_bytes)))
        source = %q(value = "x" == "x" ? "label" : 1)
        expect_refusal(2, "responds_to?(:size)", "#{source}\nputs value.responds_to?(:size)")
      end
    end
  end

  describe "#interpret" do
    it "expands a query answered by the program" do
      source = <<-'CRYSTAL'
        class Entry
          def ready? : Bool
            true
          end
        end
        puts {{Entry.has_method?(:ready?)}}
        CRYSTAL
      run_managed_source(source).should eq("true\n")
      run_managed_source(source, release: true).should eq("true\n")
    end

    context "at the boundary" do
      it "keeps a missing application method false" do
        source = "class Entry\nend\nputs {{Entry.has_method?(:missing_entry)}}"
        run_managed_source(source).should eq("false\n")
        run_managed_source(source, release: true).should eq("false\n")
      end
    end

    context "just past the boundary" do
      it "reports the argument naming a missing native method in release too" do
        source = "class Entry\nend\nputs {{Entry.has_method?(:inspect)}}"
        error = expect_raises(ManagedCompilationError, /refusal\.cr:3:/) { compile_refusal(source, release: true) }
        (error.message || "").should contain("wasm32-gc does not support has_method?(:inspect) on Entry")
      end
    end
  end

  describe "#transform" do
    it "evaluates a receiver once when a known method folds to true" do
      source = <<-'CRYSTAL'
        def text : String
          puts "receiver"
          "word"
        end
        puts text.responds_to?(:bytesize)
        CRYSTAL
      run_managed_source(source).should eq("receiver\ntrue\n")
      run_managed_source(source, release: true).should eq("receiver\ntrue\n")
    end

    context "at the boundary" do
      it "folds a known negative byte-count query" do
        run_managed_source("puts 1.responds_to?(:bytesize)").should eq("false\n")
        source = <<-'CRYSTAL'
          alias Word = Int32
          puts {{Int8.has_method?(:bytesize)}}
          puts {{Int32.has_method?(:bytesize)}}
          puts {{Word.has_method?(:bytesize)}}
          puts {{UInt64.has_method?(:bytesize)}}
          puts {{String.has_method?(:bytesize)}}
          puts {{String.has_method?(:call)}}
          CRYSTAL
        expected = "false\nfalse\nfalse\nfalse\ntrue\nfalse\n"
        run_managed_source(source).should eq(expected)
        run_managed_source(source, release: true).should eq(expected)
      end

      it "preserves the constructor's finalize check for both guest containers" do
        source = <<-'CRYSTAL'
          list = Array(Int32).new
          table = Hash(String, Int32).new
          puts list.responds_to?(:finalize)
          puts table.responds_to?(:finalize)
          puts list.responds_to?(:size)
          puts table.responds_to?(:size)
          CRYSTAL
        expected = "false\nfalse\ntrue\ntrue\n"
        run_managed_source(source).should eq(expected)
        run_managed_source(source, release: true).should eq(expected)
      end
    end

    context "just past the boundary" do
      it "requires distinct absence evidence for wider integers, metaclasses and generic macros" do
        {
          {"UInt128", "bytesize"},
          {"Int32.class", "bytesize"},
          {"Array(Int32)", "finalize"},
        }.each do |receiver, method|
          {false, true}.each do |release|
            source = "puts {{#{receiver}.has_method?(:#{method})}}"
            error = expect_raises(ManagedCompilationError, "refusal.cr:1:") { compile_refusal(source, release: release) }
            (error.message || "").lines.last.should eq("Error: wasm32-gc does not support has_method?(:#{method}) on #{receiver} with the managed prelude")
          end
        end
      end

      it "refuses an expanded query about an absent numeric method with a source diagnostic" do
        source = "macro check(value)\n  {{ value }}.responds_to?(:abs)\nend\nputs check(1)"
        error = expect_raises(ManagedCompilationError, /refusal\.cr:4:/) { compile_refusal(source) }
        (error.message || "").should contain("wasm32-gc does not support responds_to?(:abs) on Int32")
      end
    end
  end
end
