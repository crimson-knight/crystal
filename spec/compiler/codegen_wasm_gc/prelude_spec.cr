require "./spec_helper"

describe "WasmGC prelude" do
  before_each { require_wasm_gc_tools }

  describe "#[]" do
    it "reads the latest value under an existing key" do
      run_managed_source(%(h = Hash(String, UInt8).new\nh["x"] = 2_u8\nh["x"] = 3_u8\nputs h["x"])).should eq("3\n")
    end

    context "at the boundary" do
      it "reads the last initialized slot" do
        run_managed_source("a = Array(UInt8).new\na << 255_u8\nputs a[0_u8]").should eq("255\n")
      end
    end

    context "just past the boundary" do
      it "distinguishes an uninitialized slot and a missing key" do
        run_managed_source("puts Array(UInt8).new[0_u8]", exit_code: 1_u8, error_text: "Index out of bounds\n").should eq("")
        run_managed_source(%(puts Hash(String, UInt8).new["x"]), exit_code: 1_u8, error_text: "Missing hash key\n").should eq("")
        expect_raises(ManagedCompilationError, /^Error: wrong number of arguments for 'Array\(UInt8\)#\[\]' \(given 0, expected 1\)$/m) do
          compile_refusal("Array(UInt8).new.[]()")
        end
        expect_raises(ManagedCompilationError, /^Error: wrong number of arguments for 'Hash\(String, UInt8\)#\[\]' \(given 0, expected 1\)$/m) do
          compile_refusal("Hash(String, UInt8).new.[]()")
        end
      end
    end
  end

  describe "#[]?" do
    it "returns nil past the initialized prefix" do
      run_managed_source(%(puts "missing" unless Array(UInt8).new(1_u8)[0_u8]?)).should eq("missing\n")
    end

    context "at the boundary" do
      it "keeps zero distinct from nil" do
        run_managed_source(%(a = Array(UInt8).new\na << 0_u8\nputs "found" if a[0_u8]?)).should eq("found\n")
      end
    end

    context "just past the boundary" do
      it "returns nil for a negative index into an empty array" do
        run_managed_source(%(puts "missing" unless Array(UInt8).new[-1]?)).should eq("missing\n")
      end

      it "rejects a missing optional index at the call" do
        error = expect_raises(ManagedCompilationError, /refusal\.cr:1:/) do
          compile_refusal("Array(UInt8).new.[]?()")
        end
        (error.message || "").should contain("wrong number of arguments for 'Array(UInt8)#[]?' (given 0, expected 1)")
      end
    end
  end

  describe "#==" do
    it "compares the last byte of equal-length strings" do
      run_managed_source(%(puts "different" unless "ab" == "ac")).should eq("different\n")
    end

    context "at the boundary" do
      it "compares empty strings" do
        run_managed_source(%(puts "same" if "" == "")).should eq("same\n")
      end
    end

    context "just past the boundary" do
      it "rejects a missing operand" do
        expect_raises(ManagedCompilationError, /^Error: wrong number of arguments for 'String#==' \(given 0, expected 1\)$/m) do
          compile_refusal(%("a".==()))
        end
      end
    end
  end

  describe "#byte_at?" do
    it "reads a nonzero byte from a multibyte string" do
      run_managed_source(%(if value = "é".byte_at?(0_u32)\nputs value\nend)).should eq("195\n")
    end

    context "at the boundary" do
      it "returns the last packed byte" do
        run_managed_source(%(if value = "é".byte_at?(1_u8)\nputs value\nend)).should eq("169\n")
      end
    end

    context "just past the boundary" do
      it "returns nil beyond the last byte and rejects an absent index" do
        run_managed_source(%(puts "absent" unless "é".byte_at?(2_u32))).should eq("absent\n")
        expect_raises(ManagedCompilationError, /^Error: wrong number of arguments for 'String#byte_at\?' \(given 0, expected 1\)$/m) do
          compile_refusal(%("é".byte_at?))
        end
      end
    end
  end

  describe "#raise" do
    it "recovers the original message and executes ensure after rescue" do
      run_managed_source(<<-CRYSTAL).should eq("missing\ncleanup\n")
        begin
          raise "missing"
        rescue error : Exception
          puts error.message
        ensure
          puts "cleanup"
        end
        CRYSTAL
    end

    context "at the boundary" do
      it "keeps the dynamic exception class when the message is empty" do
        run_managed_source(<<-CRYSTAL).should eq("\n")
          begin
            raise IndexError.new("")
          rescue error : IndexError
            puts error.message
          end
          CRYSTAL
      end
    end

    context "just past the boundary" do
      it "refuses an omitted message or exception" do
        expect_raises(ManagedCompilationError, /^Error: wrong number of arguments for 'raise' \(given 0, expected 1\)$/m) do
          compile_refusal("raise")
        end
      end
    end
  end

  describe ".from_buffer" do
    it "preserves the bytes of a built string after another append" do
      run_managed_source(<<-CRYSTAL, native_difference: "Native String::Builder#to_s finishes the builder on the first call").should eq("first\nfirst!\n")
        builder = String::Builder.new
        builder << "first"
        snapshot = builder.to_s
        builder << "!"
        puts snapshot
        puts builder.to_s
        CRYSTAL
    end

    context "at the boundary" do
      it "accepts an empty byte buffer" do
        run_managed_source("puts String.from_buffer(Buffer(UInt8).new(0_u32))", native_difference: "Buffer is specific to the managed prelude").should eq("\n")
      end
    end

    context "just past the boundary" do
      it "rejects a reference buffer" do
        expect_raises(ManagedCompilationError, /^Error: expected argument #1 to 'String\.from_buffer' to be Buffer\(UInt8\), not Buffer\(String\)$/m) do
          compile_refusal("puts String.from_buffer(Buffer(String).new(1_u32))")
        end
      end
    end
  end

  describe "#resized" do
    it "copies only the requested prefix and keeps the source independent" do
      run_managed_source(<<-CRYSTAL, native_difference: "Buffer is specific to the managed prelude").should eq("1\n255\n0\n255\n42\n")
        bytes = Buffer(UInt8).new(2_u32)
        bytes[0_u32] = 255_u8
        bytes[1_u32] = 42_u8
        copy = bytes.resized(1_u32, 1_u32)
        puts copy.size
        puts copy[0_u32]
        copy[0_u32] = 0_u8
        puts copy[0_u32]
        puts bytes[0_u32]
        puts bytes[1_u32]
        CRYSTAL
    end

    context "at the boundary" do
      it "copies an empty prefix into an empty buffer" do
        run_managed_source("puts Buffer(UInt8).new(0_u32).resized(0_u32, 0_u32).size", native_difference: "Buffer is specific to the managed prelude").should eq("0\n")
      end
    end

    context "just past the boundary" do
      it "rejects source and destination overruns before copying" do
        run_managed_source("Buffer(UInt8).new(1_u32).resized(2_u32, 2_u32)", exit_code: 1_u8, error_text: "Invalid buffer prefix\n", native_difference: "Buffer is specific to the managed prelude").should eq("")
        run_managed_source("Buffer(UInt8).new(2_u32).resized(1_u32, 2_u32)", exit_code: 1_u8, error_text: "Invalid buffer prefix\n", native_difference: "Buffer is specific to the managed prelude").should eq("")
        expect_raises(ManagedCompilationError, /^Error: wrong number of arguments for 'Buffer\(UInt8\)#resized' \(given 1, expected 2\)$/m) do
          compile_refusal("Buffer(UInt8).new(0_u32).resized(0_u32)")
        end
      end
    end
  end

  describe "#<<" do
    it "retains the saved index on the exact insertion that grows a byte array" do
      run_managed_source(<<-CRYSTAL).should eq("0\n2\n42\n3\n0\n42\n255\n4\n42\n7\n")
        bytes = Array(UInt8).new(2_u8)
        puts bytes.size
        bytes << 0_u8
        bytes << 42_u8
        saved_index = 1_u8
        puts bytes.size
        puts bytes[saved_index]
        bytes << 255_u8
        puts bytes.size
        puts bytes[0_u8]
        puts bytes[saved_index]
        puts bytes[2_u8]
        bytes << 7_u8
        puts bytes.size
        puts bytes[saved_index]
        puts bytes[3_u8]
        CRYSTAL
    end

    context "at the boundary" do
      it "grows a zero-capacity reference array twice and keeps its first object" do
        run_managed_source(<<-CRYSTAL).should eq("0\n1\nfirst\n2\nfirst\nsecond\n")
          words = Array(String).new
          puts words.size
          words << "first"
          puts words.size
          puts words[0_u8]
          words << "second"
          puts words.size
          puts words[0_u8]
          puts words[1_u8]
          CRYSTAL
      end
    end

    context "just past the boundary" do
      it "rejects an element of a different type" do
        expect_raises(ManagedCompilationError, /^Error: expected argument #1 to 'Array\(UInt8\)#<<' to be UInt8, not String$/m) do
          compile_refusal(%(Array(UInt8).new << "wrong"))
        end
      end
    end
  end

  describe "#[]=" do
    it "replaces a map value through an equal, independently built key" do
      run_managed_source(<<-CRYSTAL).should eq("0\n2\n255\n42\nmissing\n2\n")
        counts = Hash(String, UInt8).new
        puts counts.size
        counts["left"] = 0_u8
        counts["lift"] = 42_u8
        puts counts.size
        key = String.build { |builder| builder << "left" }
        counts[key] = 255_u8
        puts counts["left"]
        puts counts["lift"]
        puts "missing" unless counts["lost"]?
        puts counts.size
        CRYSTAL
    end

    context "at the boundary" do
      it "replaces the last element without growing" do
        run_managed_source(<<-CRYSTAL).should eq("0\n255\n1\n")
          bytes = Array(UInt8).new
          bytes << 0_u8
          puts bytes[0_u32]
          bytes[0_u32] = 255_u8
          puts bytes[0_u32]
          puts bytes.size
          CRYSTAL
      end
    end

    context "just past the boundary" do
      it "accepts a negative read but requires an unsigned index and a value for assignment" do
        source = "bytes = [1_u8]\n"
        program = source + "bytes[0_u32] = 255_u8\nputs bytes[-1]"
        run_managed_source(program).should eq("255\n")
        run_managed_source(program, release: true).should eq("255\n")
        error = expect_raises(ManagedCompilationError, /refusal\.cr:2:/) do
          compile_refusal(source + "bytes[-1] = 7_u8")
        end
        (error.message || "").should contain("UInt32")
        {"bytes.[]=(0_u32)", "bytes.[]=()"}.each do |call|
          expect_raises(ManagedCompilationError, /wrong number of arguments/) { compile_refusal(source + call) }
        end
      end

      it "refuses to write an unused slot even when capacity remains" do
        run_managed_source("Array(UInt8).new(1_u8)[0_u32] = 0_u8", exit_code: 1_u8, error_text: "Index out of bounds\n").should eq("")
      end
    end
  end

  describe "#byte_at" do
    it "reads packed multibyte text after growth" do
      run_managed_source(<<-CRYSTAL).should eq("Aé\n3\n65\n195\n169\nmissing\n")
        text = String.build do |builder|
          builder << "A"
          builder << "é"
        end
        puts text
        puts text.bytesize
        puts text.byte_at(0_u8)
        puts text.byte_at(1_u8)
        puts text.byte_at(2_u8)
        puts "missing" unless text.byte_at?(3_u8)
        CRYSTAL
    end

    context "at the boundary" do
      it "reads byte zero as data" do
        run_managed_source(%(puts "\\0".byte_at(0_u8))).should eq("0\n")
      end
    end

    context "just past the boundary" do
      it "raises for the first index after the string" do
        run_managed_source(%(puts "é".byte_at(2_u8)), exit_code: 1_u8, error_text: "Index out of bounds\n").should eq("")
        expect_raises(ManagedCompilationError, /^Error: wrong number of arguments for 'String#byte_at' \(given 0, expected 1\)$/m) do
          compile_refusal(%("x".byte_at()))
        end
      end
    end
  end
end

describe "WasmGC sizes and indexes" do
  before_each { require_wasm_gc_tools }

  it "subtracts past zero from the size of an array, a hash and a string" do
    source = <<-'CRYSTAL'
      # These public results participate in overload selection as Int32.
      puts [1, 2].size.is_a?(Int32)
      puts Hash(String, Int32).new.size.is_a?(Int32)
      puts "é".bytesize.is_a?(Int32)
      puts [1, 2].size - 3
      puts Hash(String, Int32).new.size - 1
      puts "é".bytesize - 4
      size = 0
      size = [1].size
      puts size
      CRYSTAL
    expected = "true\ntrue\ntrue\n-1\n-1\n-2\n1\n"
    run_managed_source(source).should eq(expected)
    run_managed_source(source, release: true).should eq(expected)
  end

  it "counts a negative index from the end and refuses one before the first element" do
    source = <<-'CRYSTAL'
      def show(values : Array(Int32), index : Int32) : Nil
        puts "missing" unless values[index]?
        puts values[index]
      rescue error : IndexError
        puts error.message
      end
      values = [10, 20, 30]
      show(values, -1)
      show(values, -3)
      show(values, -4)
      show(values, Int32::MIN)
      show(values, 2)
      show(values, 3)
      show([] of Int32, -1)
      CRYSTAL
    failure = "missing\nIndex out of bounds\n"
    run_managed_source(source).should eq("30\n10\n#{failure * 2}30\n#{failure * 2}")
  end
end

describe "WasmGC live prefixes" do
  before_each { require_wasm_gc_tools }

  describe "#copy_from" do
    it "copies a prefix into the last available slot and preserves neighbors on refusal" do
      run_managed_source(<<-'CRYSTAL', native_difference: "Buffer is specific to the managed prelude").should eq("9\n9\n255\n9\n255\n")
        source = Buffer(UInt8).new(1_u32)
        source[0_u32] = 255_u8
        dest = Buffer(UInt8).new(2_u32)
        dest[0_u32] = 9_u8
        dest.copy_from(source, 2_u32, 0_u32)
        puts dest[0_u32]
        dest.copy_from(source, 1_u32, 1_u32)
        puts dest[0_u32]
        puts dest[1_u32]
        begin
          dest.copy_from(source, 2_u32, 1_u32)
        rescue IndexError
          puts dest[0_u32]
          puts dest[1_u32]
        end
        CRYSTAL
    end

    context "at the boundary" do
      it "allows empty buffers at zero" do
        run_managed_source("b = Buffer(UInt8).new(0_u32)\nb.copy_from(b, 0_u32, 0_u32)\nputs b.size", native_difference: "Buffer is specific to the managed prelude").should eq("0\n")
      end
    end

    context "just past the boundary" do
      it "rejects source overrun, wrapped offsets and a missing count" do
        source_only = <<-'CRYSTAL'
          source = Buffer(UInt8).new(1_u32)
          source[0_u32] = 7_u8
          dest = Buffer(UInt8).new(2_u32)
          dest[0_u32] = 3_u8
          dest[1_u32] = 5_u8
          puts dest[0_u32]
          puts dest[1_u32]
          begin
            dest.copy_from(source, 0_u32, 2_u32)
          rescue error : IndexError
            puts error.message
            puts dest[0_u32]
            puts dest[1_u32]
          end
          dest.copy_from(source, 1_u32, 1_u32)
          puts dest[0_u32]
          puts dest[1_u32]
          CRYSTAL
        {false, true}.each do |release|
          actual = run_managed_source(source_only, release: release, native_difference: "Buffer is specific to the managed prelude")
          actual.should eq("3\n5\nInvalid buffer prefix\n3\n5\n3\n7\n")
        end
        prefix = "b = Buffer(UInt8).new(1_u32)\n"
        {"0_u32, 2_u32", "4294967295_u32, 0_u32"}.each do |range|
          run_managed_source("#{prefix}b.copy_from(b, #{range})", exit_code: 1_u8, error_text: "Invalid buffer prefix\n", native_difference: "Buffer is specific to the managed prelude").should eq("")
        end
        expect_raises(ManagedCompilationError, /^Error: wrong number of arguments for 'Buffer\(UInt8\)#copy_from' \(given 2, expected 3\)$/m) do
          compile_refusal("#{prefix}b.copy_from(b, 0_u32)")
        end
      end
    end
  end

  describe "#to_s" do
    it "keeps a snapshot stable through the 64th and 65th bytes and a large append" do
      source = <<-CRYSTAL
        b = String::Builder.new
        puts b.to_s.wasm_bytes.size
        b << "#{"a" * 63}"
        saved = b.to_s
        puts saved.bytesize
        b << "X"
        puts b.to_s.wasm_bytes.size
        puts b.to_s.byte_at(63_u32)
        b << "Y"
        puts b.to_s.wasm_bytes.size
        puts b.to_s.byte_at(63_u32)
        puts b.to_s.byte_at(64_u32)
        puts saved.bytesize
        puts "end" unless saved.byte_at?(63_u32)
        b << "#{"b" * 4096}"
        puts b.to_s.bytesize
        puts b.to_s.byte_at(64_u32)
        puts b.to_s.byte_at(4160_u32)
        CRYSTAL
      run_managed_source(source, native_difference: "Only the managed prelude exposes string capacity through wasm_bytes").should eq("64\n63\n64\n88\n128\n88\n89\n63\nend\n4161\n89\n98\n")
    end

    context "at the boundary" do
      it "grows from zero and one and trims only past both strict thresholds" do
        source = <<-CRYSTAL
          a = String::Builder.new(0_u32)
          puts a.to_s.wasm_bytes.size
          a << "a"
          puts a.to_s.wasm_bytes.size
          a << "b"
          puts a.to_s
          puts a.to_s.wasm_bytes.size
          puts String::Builder.new(256_u32).to_s.wasm_bytes.size
          puts String::Builder.new(257_u32).to_s.wasm_bytes.size
          b = String::Builder.new(512_u32)
          b << "#{"b" * 255}"
          puts b.to_s.wasm_bytes.size
          b << "b"
          puts b.to_s.wasm_bytes.size
          b << "b"
          puts b.to_s.wasm_bytes.size
          CRYSTAL
        run_managed_source(source, native_difference: "Only the managed prelude exposes string capacity through wasm_bytes").should eq("0\n1\nab\n2\n256\n0\n255\n512\n512\n")
      end
    end

    context "just past the boundary" do
      it "rejects a logical size one past the backing array" do
        expect_raises(ManagedCompilationError, /^Error: wrong number of arguments for 'String::Builder#to_s' \(given 1, expected 0\)$/m) do
          compile_refusal("String::Builder.new.to_s(0_u32)")
        end
        run_managed_source("String.from_buffer(Buffer(UInt8).new(0_u32), 1_u32)", exit_code: 1_u8, error_text: "Invalid buffer prefix\n", native_difference: "Buffer is specific to the managed prelude").should eq("")
      end
    end
  end
end
