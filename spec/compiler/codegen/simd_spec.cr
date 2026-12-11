require "../../spec_helper"

# The primitive methods these specs call, as `src/float32x4.cr` and
# `src/int32x4.cr` declare them, so each spec runs without the prelude.
private SIMD_DECLARATIONS = <<-CRYSTAL
  struct Float32x4
    @[Primitive(:simd)]
    def self.new(lane0 : Float32, lane1 : Float32, lane2 : Float32, lane3 : Float32) : Float32x4
    end

    @[Primitive(:simd)]
    def self.splat(value : Float32) : Float32x4
    end

    @[Primitive(:simd)]
    def self.load(pointer : Pointer(Float32)) : Float32x4
    end

    @[Primitive(:simd)]
    def self.load_aligned(pointer : Pointer(Float32)) : Float32x4
    end

    @[Primitive(:simd)]
    def self.from_bits(bits : Int32x4) : Float32x4
    end

    @[Primitive(:simd)]
    def store(pointer : Pointer(Float32)) : Nil
    end

    @[Primitive(:simd)]
    def store_aligned(pointer : Pointer(Float32)) : Nil
    end

    @[Primitive(:simd)]
    def unsafe_fetch(index : Int32) : Float32
    end

    @[Primitive(:simd)]
    def +(other : Float32x4) : Float32x4
    end

    @[Primitive(:simd)]
    def -(other : Float32x4) : Float32x4
    end

    @[Primitive(:simd)]
    def *(other : Float32x4) : Float32x4
    end

    @[Primitive(:simd)]
    def /(other : Float32x4) : Float32x4
    end

    @[Primitive(:simd)]
    def - : Float32x4
    end

    @[Primitive(:simd)]
    def abs : Float32x4
    end

    @[Primitive(:simd)]
    def sqrt : Float32x4
    end

    @[Primitive(:simd)]
    def min(other : Float32x4) : Float32x4
    end

    @[Primitive(:simd)]
    def max(other : Float32x4) : Float32x4
    end

    @[Primitive(:simd)]
    def fma(multiplier : Float32x4, addend : Float32x4) : Float32x4
    end

    @[Primitive(:simd)]
    def lanes_less_than(other : Float32x4) : Int32x4
    end

    @[Primitive(:simd)]
    def lanes_not_equal(other : Float32x4) : Int32x4
    end

    @[Primitive(:simd)]
    def shuffle_lanes(other : Float32x4, index0 : Int32, index1 : Int32, index2 : Int32, index3 : Int32) : Float32x4
    end

    @[Primitive(:simd)]
    def swizzle(index0 : Int32, index1 : Int32, index2 : Int32, index3 : Int32) : Float32x4
    end

    @[Primitive(:simd)]
    def to_bits : Int32x4
    end
  end

  struct Int32x4
    @[Primitive(:simd)]
    def self.new(lane0 : Int32, lane1 : Int32, lane2 : Int32, lane3 : Int32) : Int32x4
    end

    @[Primitive(:simd)]
    def unsafe_fetch(index : Int32) : Int32
    end

    @[Primitive(:simd)]
    def &+(other : Int32x4) : Int32x4
    end

    @[Primitive(:simd)]
    def &(other : Int32x4) : Int32x4
    end

    @[Primitive(:simd)]
    def ~ : Int32x4
    end

    @[Primitive(:simd)]
    def min(other : Int32x4) : Int32x4
    end

    @[Primitive(:simd)]
    def lanes_greater_than(other : Int32x4) : Int32x4
    end

    @[Primitive(:simd)]
    def select_lanes(if_true : Float32x4, if_false : Float32x4) : Float32x4
    end

    @[Primitive(:simd)]
    def to_f32 : Float32x4
    end

    @[Primitive(:simd)]
    def shuffle_lanes(other : Int32x4, index0 : Int32, index1 : Int32, index2 : Int32, index3 : Int32) : Int32x4
    end

    @[Primitive(:simd)]
    def swizzle(index0 : Int32, index1 : Int32, index2 : Int32, index3 : Int32) : Int32x4
    end
  end
  CRYSTAL

private def simd_ir(body : String) : String
  codegen("#{SIMD_DECLARATIONS}\n#{body}").to_s
end

describe "Code gen: SIMD vector types" do
  it "lowers Float32x4 to <4 x float> and Int32x4 to <4 x i32>" do
    ir = simd_ir(<<-CRYSTAL)
      a = Float32x4.splat(1.5_f32)
      b = Int32x4.new(1, 2, 3, 4)
      CRYSTAL
    ir.should contain("<4 x float>")
    ir.should contain("<4 x i32>")
  end

  it "lowers arithmetic to one vector instruction each" do
    ir = simd_ir(<<-CRYSTAL)
      a = Float32x4.splat(2.0_f32)
      b = Float32x4.new(1.0_f32, 2.0_f32, 3.0_f32, 4.0_f32)
      c = -(a + b - a * b / a)
      i = Int32x4.new(1, 2, 3, 4)
      j = ~(i &+ i) & i
      CRYSTAL
    ["fadd <4 x float>", "fsub <4 x float>", "fmul <4 x float>", "fdiv <4 x float>", "fneg <4 x float>",
     "add <4 x i32>", "and <4 x i32>", "xor <4 x i32>"].each do |instruction|
      ir.should contain(instruction)
    end
  end

  it "lowers abs, sqrt, fma and integer min to vector intrinsics" do
    ir = simd_ir(<<-CRYSTAL)
      a = Float32x4.splat(2.0_f32)
      b = a.abs.sqrt.fma(a, a)
      i = Int32x4.new(1, 2, 3, 4)
      j = i.min(i)
      CRYSTAL
    ["@llvm.fabs.v4f32", "@llvm.sqrt.v4f32", "@llvm.fma.v4f32", "@llvm.smin.v4i32"].each do |intrinsic|
      ir.should contain(intrinsic)
    end
  end

  it "lowers float min and max to llvm.minimum/maximum from LLVM 19, and to compares and selects before it" do
    ir = simd_ir(<<-CRYSTAL)
      def limit(a : Float32x4, b : Float32x4)
        a.min(b).max(b)
      end

      limit(Float32x4.splat(1.0_f32), Float32x4.splat(2.0_f32))
      CRYSTAL
    {% if LibLLVM::IS_LT_190 %}
      ir.should_not contain("@llvm.minimum")
      ir.should_not contain("@llvm.maximum")
      ["fcmp olt <4 x float>", "fcmp ogt <4 x float>", "fcmp oeq <4 x float>", "fcmp uno <4 x float>",
       "or <4 x i32>", "and <4 x i32>"].each do |instruction|
        ir.should contain(instruction)
      end
    {% else %}
      ir.should contain("@llvm.minimum.v4f32")
      ir.should contain("@llvm.maximum.v4f32")
    {% end %}
  end

  it "lowers comparisons to a vector compare widened to a lane mask, and select to a vector select" do
    ir = simd_ir(<<-CRYSTAL)
      def compare(a : Float32x4, b : Float32x4, i : Int32x4, j : Int32x4)
        mask = a.lanes_less_than(b)
        other = a.lanes_not_equal(b)
        greater = i.lanes_greater_than(j)
        mask.select_lanes(a, b)
      end

      compare(Float32x4.splat(1.0_f32), Float32x4.splat(2.0_f32), Int32x4.new(1, 2, 3, 4), Int32x4.new(4, 3, 2, 1))
      CRYSTAL
    ir.should contain("fcmp olt <4 x float>")
    ir.should contain("fcmp une <4 x float>")
    ir.should contain("icmp sgt <4 x i32>")
    ir.should contain("sext <4 x i1>")
    ir.should contain("select <4 x i1>")
  end

  it "lowers shuffles and swizzles to shufflevector with a constant mask" do
    ir = simd_ir(<<-CRYSTAL)
      def rearrange(a : Float32x4, b : Float32x4)
        a.shuffle_lanes(b, 0, 4, 1, 5).swizzle(3, 2, 1, 0)
      end

      rearrange(Float32x4.splat(1.0_f32), Float32x4.splat(2.0_f32))
      CRYSTAL
    ir.should contain("<4 x i32> <i32 0, i32 4, i32 1, i32 5>")
    ir.should contain("<4 x i32> <i32 3, i32 2, i32 1, i32 0>")
  end

  it "lowers loads and stores with the alignment each one promises" do
    ir = simd_ir(<<-CRYSTAL)
      data = uninitialized StaticArray(Float32, 8)
      pointer = pointerof(data).as(Pointer(Float32))
      a = Float32x4.load(pointer)
      b = Float32x4.load_aligned(pointer)
      a.store(pointer)
      b.store_aligned(pointer)
      CRYSTAL
    ir.should match(/load <4 x float>, ptr %\S+, align 4/)
    ir.should match(/load <4 x float>, ptr %\S+, align 16/)
    ir.should match(/store <4 x float> %\S+, ptr %\S+, align 4/)
    ir.should match(/store <4 x float> %\S+, ptr %\S+, align 16/)
  end

  it "lowers bit casts and integer conversion" do
    ir = simd_ir(<<-CRYSTAL)
      def convert(a : Float32x4, i : Int32x4)
        back = Float32x4.from_bits(a.to_bits)
        i.to_f32
      end

      convert(Float32x4.splat(2.0_f32), Int32x4.new(1, 2, 3, 4))
      CRYSTAL
    ir.should contain("bitcast <4 x float>")
    ir.should contain("sitofp <4 x i32>")
  end

  it "runs vector arithmetic and lane reads" do
    run(<<-CRYSTAL).to_f32.should eq(8.0_f32)
      #{SIMD_DECLARATIONS}
      a = Float32x4.new(1.0_f32, 2.0_f32, 3.0_f32, 4.0_f32)
      b = a.swizzle(3, 2, 1, 0) * Float32x4.splat(2.0_f32)
      b.unsafe_fetch(0)
      CRYSTAL
  end

  it "runs shuffles in lane order" do
    run(<<-CRYSTAL).to_i.should eq(3513)
      #{SIMD_DECLARATIONS}
      a = Int32x4.new(0, 1, 2, 3)
      b = a.to_f32.shuffle_lanes(Float32x4.splat(5.0_f32), 2, 4, 1, 3)
      (b.unsafe_fetch(0) * 1000 + b.unsafe_fetch(1) * 100 + b.unsafe_fetch(2) * 10 + b.unsafe_fetch(3) * 1 + 1000).to_i!
      CRYSTAL
  end

  it "runs a select on a comparison mask" do
    run(<<-CRYSTAL).to_f32.should eq(30.0_f32)
      #{SIMD_DECLARATIONS}
      a = Float32x4.new(1.0_f32, 5.0_f32, 3.0_f32, 7.0_f32)
      limit = Float32x4.splat(4.0_f32)
      chosen = a.lanes_less_than(limit).select_lanes(Float32x4.splat(10.0_f32), Float32x4.splat(0.0_f32))
      chosen.unsafe_fetch(0) + chosen.unsafe_fetch(1) + chosen.unsafe_fetch(2) + chosen.unsafe_fetch(3) + 10.0_f32
      CRYSTAL
  end

  describe "lane indices (checked during semantic analysis, so a type-only build refuses them too)" do
    it "refuses a variable" do
      assert_error <<-CRYSTAL, "lane index must be an integer literal, such as 0 or 3"
        #{SIMD_DECLARATIONS}
        index = 1
        Float32x4.splat(1.0_f32).swizzle(0, index, 2, 3)
        CRYSTAL
    end

    it "refuses a constant" do
      assert_error <<-CRYSTAL, "lane index must be an integer literal, such as 0 or 3"
        #{SIMD_DECLARATIONS}
        LANE = 2
        Float32x4.splat(1.0_f32).swizzle(LANE, 0, 0, 0)
        CRYSTAL
    end

    it "refuses a constant expression" do
      assert_error <<-CRYSTAL, "lane index must be an integer literal, such as 0 or 3", inject_primitives: true
        #{SIMD_DECLARATIONS}
        Float32x4.splat(1.0_f32).shuffle_lanes(Float32x4.splat(2.0_f32), 1 &+ 1, 0, 0, 0)
        CRYSTAL
    end

    it "refuses a parameter forwarded by a method" do
      assert_error <<-CRYSTAL, "lane index must be an integer literal, such as 0 or 3"
        #{SIMD_DECLARATIONS}
        def pick(vector : Float32x4, lane : Int32)
          vector.swizzle(lane, lane, lane, lane)
        end

        pick(Float32x4.splat(1.0_f32), 0)
        CRYSTAL
    end

    it "refuses a proc pointer, whose indices are not literals" do
      assert_error <<-CRYSTAL, "lane index must be an integer literal, such as 0 or 3"
        #{SIMD_DECLARATIONS}
        vector = Float32x4.splat(1.0_f32)
        ->vector.swizzle(Int32, Int32, Int32, Int32)
        CRYSTAL
    end

    it "accepts Float32x4#shuffle_lanes indices 0 and 7 and refuses -1 and 8" do
      simd_ir(<<-CRYSTAL).should contain("<i32 7, i32 0, i32 0, i32 0>")
        def last_lane(a : Float32x4, b : Float32x4)
          a.shuffle_lanes(b, 7, 0, 0, 0)
        end

        last_lane(Float32x4.splat(1.0_f32), Float32x4.splat(2.0_f32))
        CRYSTAL
      assert_error "#{SIMD_DECLARATIONS}\nFloat32x4.splat(1.0_f32).shuffle_lanes(Float32x4.splat(2.0_f32), 8, 0, 0, 0)",
        "lane index 8 out of range (0...8)"
      assert_error "#{SIMD_DECLARATIONS}\nFloat32x4.splat(1.0_f32).shuffle_lanes(Float32x4.splat(2.0_f32), 0, 0, 0, -1)",
        "lane index -1 out of range (0...8)"
    end

    it "accepts Float32x4#swizzle indices 0 and 3 and refuses -1 and 4" do
      simd_ir(<<-CRYSTAL).should contain("<i32 3, i32 0, i32 3, i32 0>")
        def last_lane(a : Float32x4)
          a.swizzle(3, 0, 3, 0)
        end

        last_lane(Float32x4.splat(1.0_f32))
        CRYSTAL
      assert_error "#{SIMD_DECLARATIONS}\nFloat32x4.splat(1.0_f32).swizzle(4, 0, 0, 0)", "lane index 4 out of range (0...4)"
      assert_error "#{SIMD_DECLARATIONS}\nFloat32x4.splat(1.0_f32).swizzle(-1, 0, 0, 0)", "lane index -1 out of range (0...4)"
    end

    it "accepts Int32x4#shuffle_lanes indices 0 and 7 and refuses -1 and 8" do
      simd_ir(<<-CRYSTAL).should contain("<i32 0, i32 7, i32 0, i32 7>")
        def mix(a : Int32x4, b : Int32x4)
          a.shuffle_lanes(b, 0, 7, 0, 7)
        end

        mix(Int32x4.new(1, 2, 3, 4), Int32x4.new(5, 6, 7, 8))
        CRYSTAL
      assert_error "#{SIMD_DECLARATIONS}\nInt32x4.new(1, 2, 3, 4).shuffle_lanes(Int32x4.new(1, 2, 3, 4), 8, 0, 0, 0)",
        "lane index 8 out of range (0...8)"
      assert_error "#{SIMD_DECLARATIONS}\nInt32x4.new(1, 2, 3, 4).shuffle_lanes(Int32x4.new(1, 2, 3, 4), -1, 0, 0, 0)",
        "lane index -1 out of range (0...8)"
    end

    it "accepts Int32x4#swizzle indices 0 and 3 and refuses -1 and 4" do
      simd_ir(<<-CRYSTAL).should contain("<i32 0, i32 3, i32 3, i32 0>")
        def turn(a : Int32x4)
          a.swizzle(0, 3, 3, 0)
        end

        turn(Int32x4.new(1, 2, 3, 4))
        CRYSTAL
      assert_error "#{SIMD_DECLARATIONS}\nInt32x4.new(1, 2, 3, 4).swizzle(0, 0, 0, 4)", "lane index 4 out of range (0...4)"
      assert_error "#{SIMD_DECLARATIONS}\nInt32x4.new(1, 2, 3, 4).swizzle(0, -1, 0, 0)", "lane index -1 out of range (0...4)"
    end

    it "accepts indices passed by name, in order" do
      simd_ir(<<-CRYSTAL).should contain("<i32 3, i32 0, i32 3, i32 0>")
        def turn(a : Float32x4)
          a.swizzle(index0: 3, index1: 0, index2: 3, index3: 0)
        end

        turn(Float32x4.splat(1.0_f32))
        CRYSTAL
    end

    it "accepts indices passed by name, out of order" do
      simd_ir(<<-CRYSTAL).should contain("<i32 3, i32 0, i32 3, i32 0>")
        def turn(a : Float32x4)
          a.swizzle(index3: 0, index1: 0, index0: 3, index2: 3)
        end

        turn(Float32x4.splat(1.0_f32))
        CRYSTAL
    end

    it "accepts shuffle_lanes with positional and named indices mixed" do
      simd_ir(<<-CRYSTAL).should contain("<i32 7, i32 1, i32 2, i32 4>")
        def mix(a : Float32x4, b : Float32x4)
          a.shuffle_lanes(b, 7, 1, 2, index3: 4)
        end

        mix(Float32x4.splat(1.0_f32), Float32x4.splat(2.0_f32))
        CRYSTAL
    end

    it "accepts shuffle_lanes with every argument named, out of order" do
      simd_ir(<<-CRYSTAL).should contain("<i32 7, i32 1, i32 2, i32 4>")
        def mix(a : Int32x4, b : Int32x4)
          a.shuffle_lanes(index2: 2, other: b, index0: 7, index3: 4, index1: 1)
        end

        mix(Int32x4.new(1, 2, 3, 4), Int32x4.new(5, 6, 7, 8))
        CRYSTAL
    end

    it "runs a swizzle with indices passed by name, out of order" do
      run(<<-CRYSTAL).to_f32.should eq(3012_f32)
        #{SIMD_DECLARATIONS}
        lanes = Float32x4.new(0.0_f32, 1.0_f32, 2.0_f32, 3.0_f32).swizzle(index3: 2, index1: 0, index0: 3, index2: 1)
        lanes.unsafe_fetch(0) * 1000.0_f32 + lanes.unsafe_fetch(1) * 100.0_f32 + lanes.unsafe_fetch(2) * 10.0_f32 + lanes.unsafe_fetch(3)
        CRYSTAL
    end

    it "refuses a named index out of range, with every index named" do
      assert_error "#{SIMD_DECLARATIONS}\nFloat32x4.splat(1.0_f32).swizzle(index0: 8, index1: 0, index2: 0, index3: 0)",
        "lane index 8 out of range (0...4)"
      assert_error "#{SIMD_DECLARATIONS}\nFloat32x4.splat(1.0_f32).swizzle(index0: 4, index1: 0, index2: 0, index3: 0)",
        "lane index 4 out of range (0...4)"
    end

    it "refuses a named constant" do
      assert_error <<-CRYSTAL, "lane index must be an integer literal, such as 0 or 3"
        #{SIMD_DECLARATIONS}
        LANE = 2
        Float32x4.splat(1.0_f32).swizzle(index0: LANE, index1: 0, index2: 0, index3: 0)
        CRYSTAL
    end

    it "refuses a named variable passed out of order" do
      assert_error <<-CRYSTAL, "lane index must be an integer literal, such as 0 or 3"
        #{SIMD_DECLARATIONS}
        index = 1
        Float32x4.splat(1.0_f32).swizzle(index3: 0, index2: 0, index1: index, index0: 0)
        CRYSTAL
    end

    it "refuses a named index out of range after positional ones" do
      assert_error "#{SIMD_DECLARATIONS}\nFloat32x4.splat(1.0_f32).swizzle(0, 1, 2, index3: 9)",
        "lane index 9 out of range (0...4)"
    end

    it "refuses a named expression" do
      assert_error <<-CRYSTAL, "lane index must be an integer literal, such as 0 or 3", inject_primitives: true
        #{SIMD_DECLARATIONS}
        Float32x4.splat(1.0_f32).swizzle(index0: 1 &+ 1, index1: 0, index2: 0, index3: 0)
        CRYSTAL
    end

    it "refuses an Int32x4 named index out of range, out of order" do
      assert_error "#{SIMD_DECLARATIONS}\nInt32x4.new(1, 2, 3, 4).swizzle(index2: 4, index0: 0, index1: 0, index3: 0)",
        "lane index 4 out of range (0...4)"
    end

    it "refuses a named index out of range on a union of vector types" do
      assert_error <<-CRYSTAL, "lane index 9 out of range (0...4)"
        #{SIMD_DECLARATIONS}
        def either(flag : Bool)
          flag ? Float32x4.splat(1.0_f32) : Int32x4.new(1, 2, 3, 4)
        end

        either(true).swizzle(index0: 9, index1: 0, index2: 0, index3: 0)
        CRYSTAL
    end

    it "runs a swizzle with named indices out of order on a union of vector types" do
      run(<<-CRYSTAL).to_f32.should eq(3210_f32)
        #{SIMD_DECLARATIONS}
        def either(flag : Bool)
          flag ? Float32x4.new(0.0_f32, 1.0_f32, 2.0_f32, 3.0_f32) : Int32x4.new(0, 1, 2, 3)
        end

        lanes = either(true).swizzle(index3: 0, index0: 3, index1: 2, index2: 1)
        if lanes.is_a?(Float32x4)
          lanes.unsafe_fetch(0) * 1000.0_f32 + lanes.unsafe_fetch(1) * 100.0_f32 + lanes.unsafe_fetch(2) * 10.0_f32 + lanes.unsafe_fetch(3)
        else
          0.0_f32
        end
        CRYSTAL
    end

    it "leaves the named arguments of a call as written, for another swizzle reached when the receiver widens" do
      run(<<-CRYSTAL).to_i.should eq(123)
        #{SIMD_DECLARATIONS}
        class Foo
          def swizzle(index3 : Int32, index2 : Int32, index1 : Int32, index0 : Int32)
            index0 &* 1000 &+ index1 &* 100 &+ index2 &* 10 &+ index3
          end
        end

        receiver = Float32x4.splat(1.0_f32)
        result = 0
        round = 0
        while round < 2
          answer = receiver.swizzle(index3: 3, index2: 2, index1: 1, index0: 0)
          result = answer if answer.is_a?(Int32)
          receiver = Foo.new
          round &+= 1
        end
        result
        CRYSTAL
    end

    it "leaves the named arguments of a call as written, for a keyword-only swizzle reached when the receiver widens" do
      run(<<-CRYSTAL).to_i.should eq(123)
        #{SIMD_DECLARATIONS}
        struct Vec
          def swizzle(*, index0 : Int32, index1 : Int32, index2 : Int32, index3 : Int32)
            index0 &* 1000 &+ index1 &* 100 &+ index2 &* 10 &+ index3
          end
        end

        receiver = Float32x4.splat(1.0_f32)
        result = 0
        round = 0
        while round < 2
          answer = receiver.swizzle(index0: 0, index1: 1, index2: 2, index3: 3)
          result = answer if answer.is_a?(Int32)
          receiver = Vec.new
          round &+= 1
        end
        result
        CRYSTAL
    end

    it "refuses a shuffle_lanes named index out of range, out of order" do
      assert_error <<-CRYSTAL, "lane index 8 out of range (0...8)"
        #{SIMD_DECLARATIONS}
        vector = Float32x4.splat(1.0_f32)
        vector.shuffle_lanes(vector, index3: 0, index0: 8, index1: 0, index2: 0)
        CRYSTAL
    end
  end

  describe "lib declarations (no SIMD vector crosses the C boundary by value)" do
    by_value_message = "Float32x4 cannot cross the C boundary by value"

    it "refuses a fun parameter" do
      assert_error "lib LibProbe\n  fun probe(value : Float32x4) : Int32\nend", by_value_message
    end

    it "refuses a fun return type" do
      assert_error "lib LibProbe\n  fun probe : Float32x4\nend", by_value_message
    end

    it "refuses a struct field" do
      assert_error "lib LibProbe\n  struct Holder\n    value : Float32x4\n  end\nend", by_value_message
    end

    it "refuses a union field" do
      assert_error "lib LibProbe\n  union Holder\n    value : Float32x4\n  end\nend", by_value_message
    end

    it "refuses a callback that takes or returns a vector" do
      assert_error "lib LibProbe\n  fun probe(callback : Float32x4 -> Int32) : Int32\nend", by_value_message
      assert_error "lib LibProbe\n  fun probe(callback : Int32 -> Float32x4) : Int32\nend", by_value_message
    end

    it "refuses a typedef" do
      assert_error "lib LibProbe\n  type Vector = Float32x4\nend", by_value_message
    end

    it "refuses an external variable" do
      assert_error "lib LibProbe\n  $vector : Float32x4\nend", by_value_message
    end

    it "refuses a fun parameter through an alias" do
      assert_error "lib LibProbe\n  alias Vector = Float32x4\n  fun probe(value : Vector) : Int32\nend", by_value_message
    end

    it "refuses an exported fun parameter and return type" do
      assert_error "fun probe(value : Float32x4) : Int32\n  0\nend", by_value_message
      assert_error "#{SIMD_DECLARATIONS}\nfun probe : Float32x4\n  Float32x4.splat(1.0_f32)\nend", by_value_message
    end

    it "refuses a StaticArray of vectors by value" do
      assert_error "lib LibProbe\n  fun probe(values : StaticArray(Float32x4, 4)) : Int32\nend", by_value_message
    end

    it "refuses a Tuple and a NamedTuple holding a vector" do
      assert_error "lib LibProbe\n  fun probe(values : {Float32x4, Int32}) : Int32\nend", by_value_message
      assert_error "lib LibProbe\n  fun probe(values : {vector: Float32x4}) : Int32\nend", by_value_message
    end

    it "refuses a nilable vector parameter" do
      assert_error "lib LibProbe\n  fun probe(value : Float32x4?) : Int32\nend", by_value_message
    end

    it "refuses a vector passed to a variadic fun" do
      assert_error <<-CRYSTAL, by_value_message
        #{SIMD_DECLARATIONS}
        lib LibProbe
          fun probe(count : Int32, ...) : Int32
        end

        LibProbe.probe(1, Float32x4.splat(1.0_f32))
        CRYSTAL
    end

    it "refuses a pointer to a callback that takes or returns a vector, since calling it passes the vector by value" do
      assert_error "lib LibProbe\n  fun probe(callback : (Float32x4 -> Int32)*) : Int32\nend", by_value_message
      assert_error "lib LibProbe\n  fun probe(callback : (Int32 -> Float32x4)*) : Int32\nend", by_value_message
    end

    it "refuses a pointer to a pointer to a callback that takes a vector" do
      assert_error "lib LibProbe\n  fun probe(callback : (Float32x4 -> Int32)**) : Int32\nend", by_value_message
      assert_error "lib LibProbe\n  fun probe(callback : (Float32x4 -> Int32)***) : Int32\nend", by_value_message
    end

    it "refuses a pointer to a static array or a tuple holding a callback that takes a vector" do
      assert_error "lib LibProbe\n  fun probe(callback : Pointer(StaticArray(Proc(Float32x4, Int32), 2))) : Int32\nend", by_value_message
      assert_error "lib LibProbe\n  fun probe(callback : Pointer({Proc(Float32x4, Int32), Int32})) : Int32\nend", by_value_message
    end

    it "keeps the generic message for a pointer to a callback without vectors" do
      assert_error "lib LibProbe\n  fun probe(callback : (String -> Int32)**) : Int32\nend",
        "only primitive types, pointers, structs, unions, enums and tuples are allowed in lib declarations"
    end

    it "keeps the generic message for a variadic argument whose to_unsafe returns a class" do
      assert_error <<-CRYSTAL, "converted Wrapper invoking to_unsafe, but Holder is not a primitive type"
        class Holder
        end

        struct Wrapper
          def to_unsafe
            Holder.new
          end
        end

        lib LibProbe
          fun probe(count : Int32, ...) : Int32
        end

        LibProbe.probe(1, Wrapper.new)
        CRYSTAL
    end

    it "refuses a variadic argument whose to_unsafe returns a vector" do
      assert_error <<-CRYSTAL, by_value_message
        #{SIMD_DECLARATIONS}
        struct Wrapper
          def to_unsafe
            Float32x4.splat(1.0_f32)
          end
        end

        lib LibProbe
          fun probe(count : Int32, ...) : Int32
        end

        LibProbe.probe(1, Wrapper.new)
        CRYSTAL
    end

    it "accepts a pointer to a pointer to a vector" do
      assert_no_errors "lib LibProbe\n  fun probe(values : Float32x4**) : Int32\nend"
    end

    it "accepts a pointer to a callback that takes a pointer to a vector" do
      assert_no_errors "lib LibProbe\n  fun probe(callback : (Float32x4* -> Int32)*) : Int32\nend"
    end

    it "refuses an extern struct field" do
      assert_error <<-CRYSTAL, by_value_message
        #{SIMD_DECLARATIONS}
        @[Extern]
        struct Holder
          @value = Float32x4.splat(0.0_f32)
        end

        Holder.new
        CRYSTAL
    end

    it "accepts any pointer, which passes only an address" do
      assert_no_errors <<-CRYSTAL
        lib LibProbe
          fun probe(values : StaticArray(Float32x4, 4)*, pair : {Float32x4, Int32}*, named : Pointer({vector: Float32x4})) : Int32
          fun probe_tuple(values : {Float32x4*, Int32}) : Int32
        end

        @[Extern]
        struct Holder
          def initialize(@values : StaticArray(Float32x4, 4)*)
          end
        end
        CRYSTAL
    end

    it "accepts a pointer to a vector as a parameter, a return type and a field" do
      assert_no_errors <<-CRYSTAL
        lib LibProbe
          struct Holder
            values : Float32x4*
          end

          fun probe(values : Float32x4*, count : Int32) : Float32x4*
          fun probe_callback(callback : Float32x4* -> Int32) : Int32
        end
        CRYSTAL
    end
  end

  it "gives a union holding a vector the vector's 16-byte alignment, on every LLVM version" do
    # Before LLVM 18, i128 is 8-aligned on x86_64, so a union payload of i128
    # would put the vector's 16-byte loads and stores in an 8-aligned slot.
    run("#{SIMD_DECLARATIONS}\nalignof(Float32x4 | Nil) &+ alignof(Int32x4 | Int32)").to_i.should eq(32)
    simd_ir(<<-CRYSTAL).should match(/alloca %"\(Float32x4 \| Nil\)", align 16/)
      def pick(flag : Bool) : Float32x4 | Nil
        flag ? Float32x4.splat(1.0_f32) : nil
      end

      pick(true)
      CRYSTAL
  end

  it "keeps the integer payload and alignment of a union without a vector, on the LLVM the spec runs on" do
    run("alignof(Int128 | Nil) &- alignof(Int128)").to_i.should eq(0)
    run("alignof(Int64 | Float64 | Bool) &- alignof(Int64)").to_i.should eq(0)
    ir = codegen(<<-CRYSTAL).to_s
      def wide(flag : Bool) : Int128 | Nil
        flag ? 1_i128 : nil
      end

      def mixed(choice : Int32) : Int64 | Float64 | Bool
        choice == 0 ? 1_i64 : (choice == 1 ? 2.0 : true)
      end

      wide(true)
      mixed(0)
      CRYSTAL
    ir.should match(/%"\(Int128 \| Nil\)" = type \{ i32, \[\d+ x i(64|128)\] \}/)
    ir.should match(/%"\(Bool \| Float64 \| Int64\)" = type \{ i32, \[1 x i64\] \}/)
  end

  it "gives the vector types the size and alignment of a 128-bit register" do
    run("#{SIMD_DECLARATIONS}\nsizeof(Float32x4) &+ alignof(Int32x4)").to_i.should eq(32)
  end
end
