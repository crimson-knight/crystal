require "./spec_helper"

describe "WasmGC prelude" do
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
        expect_raises(Exception, /Index out of bounds/) { run_managed_source("puts Array(UInt8).new[0_u8]") }
        expect_raises(Exception, /Missing hash key/) { run_managed_source(%(puts Hash(String, UInt8).new["x"])) }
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
      it "rejects a negative signed index before execution" do
        expect_raises(Exception, /UInt8|UInt32/) { run_managed_source("Array(UInt8).new[-1]?") }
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
        expect_raises(Exception, /wrong number of arguments/) { run_managed_source(%("a".==())) }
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
        expect_raises(Exception, /wrong number of arguments/) do
          run_managed_source(%("é".byte_at?))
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
        expect_raises(Exception, /wrong number of arguments/) do
          run_managed_source("raise")
        end
      end
    end
  end

  describe ".from_buffer" do
    it "preserves the bytes of a built string after another append" do
      run_managed_source(<<-CRYSTAL).should eq("first\nfirst!\n")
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
        run_managed_source("puts String.from_buffer(Buffer(UInt8).new(0_u32))").should eq("\n")
      end
    end

    context "just past the boundary" do
      it "rejects a reference buffer" do
        expect_raises(Exception, /Buffer\(UInt8\)/) do
          run_managed_source("puts String.from_buffer(Buffer(String).new(1_u32))")
        end
      end
    end
  end

  describe "#resized" do
    it "copies only the requested prefix and keeps the source independent" do
      run_managed_source(<<-CRYSTAL).should eq("1\n255\n0\n255\n42\n")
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
        run_managed_source("puts Buffer(UInt8).new(0_u32).resized(0_u32, 0_u32).size").should eq("0\n")
      end
    end

    context "just past the boundary" do
      it "rejects source and destination overruns before copying" do
        expect_raises(Exception, /Invalid buffer prefix/) do
          run_managed_source("Buffer(UInt8).new(1_u32).resized(2_u32, 2_u32)")
        end
        expect_raises(Exception, /Invalid buffer prefix/) do
          run_managed_source("Buffer(UInt8).new(2_u32).resized(1_u32, 2_u32)")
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
        expect_raises(Exception, /UInt8/) do
          run_managed_source(%(Array(UInt8).new << "wrong"))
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
      it "refuses to write an unused slot even when capacity remains" do
        expect_raises(Exception, /Index out of bounds/) do
          run_managed_source("Array(UInt8).new(1_u8)[0_u32] = 0_u8")
        end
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
        expect_raises(Exception, /Index out of bounds/) do
          run_managed_source(%(puts "é".byte_at(2_u8)))
        end
      end
    end
  end
end
