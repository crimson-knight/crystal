require "../spec_helper"
require "../../../src/compiler/crystal/frontend/frontend_location_table"

private def with_frontend_locations(& : Crystal::FrontendLocationTable ->) : Nil
  fiber = Fiber.current
  previous = fiber.frontend_location_table
  table = Crystal::FrontendLocationTable.new
  begin
    fiber.frontend_location_table = table
    yield table
  ensure
    fiber.frontend_location_table = previous
  end
end

# Model an Int32-sized table with just its final slot backed by storage.
private class OverflowEdgeTable < Crystal::FrontendLocationTable
  private LAST_SLOT = 2_147_483_646_u32

  protected def overflow_count : UInt32
    LAST_SLOT + super
  end

  def overflow_at(index : UInt32) : {UInt32, Int32, Int32}
    raise IndexError.new if index < LAST_SLOT
    super(index - LAST_SLOT)
  end
end

describe Crystal::FrontendLocationTable do
  describe "#append_file" do
    it "keeps the original index when a macro expansion is registered" do
      with_frontend_locations do |table|
        file = table.file_index("main.cr")
        expansion = Crystal::VirtualFile.new(Crystal::Macro.new("example", [] of Crystal::Arg, Crystal::Nop.new), "", nil)
        expansion.file_index.should eq(file + 1_u32)
        table.filename_at(file).should eq("main.cr")
        table.filename_at(expansion.file_index).should eq(expansion)
      end
    end

    context "at the boundary of the first assigned index" do
      it "starts after both reserved slots" do
        table = Crystal::FrontendLocationTable.new
        table.append_file("first").should eq(2_u32)
        table.entry_count.should eq(3_u32)
      end
    end

    context "just past the boundary of the last appended file" do
      it "leaves the next filename unassigned" do
        table = Crystal::FrontendLocationTable.new
        index = table.append_file("only")
        table.filename_at(index + 1_u32).should be_nil
      end
    end
  end

  describe "#filename_at" do
    it "returns nil for the reserved and unallocated indexes" do
      table = Crystal::FrontendLocationTable.new
      table.filename_at(0_u32).should be_nil
      table.filename_at(1_u32).should be_nil
      table.filename_at(UInt32::MAX).should be_nil
    end

    context "at the boundary of registered filenames" do
      it "returns the most recently registered path" do
        table = Crystal::FrontendLocationTable.new
        index = table.file_index("last.cr")
        table.filename_at(index).should eq("last.cr")
      end
    end

    context "just past the boundary of the last registered filename" do
      it "leaves an unassigned index empty until registration" do
        table = Crystal::FrontendLocationTable.new
        index = table.file_index("first.cr") + 1_u32
        table.filename_at(index).should be_nil
        table.file_index("second.cr").should eq(index)
        table.filename_at(index).should eq("second.cr")
      end
    end
  end

  describe "#add_overflow" do
    it "allocates the first slot at zero and leaves the previous slot readable" do
      table = Crystal::FrontendLocationTable.new
      file = table.file_index("main.cr")
      table.entry_count.should eq(3_u32)
      table.add_overflow(file, 1, 65_536).should eq(0_u32)
      table.entry_count.should eq(4_u32)
      table.add_overflow(file, 2, 65_536).should eq(1_u32)
      table.overflow_at(0_u32).should eq({file, 1, 65_536})
      table.overflow_at(1_u32).should eq({file, 2, 65_536})
    end

    it "returns the last legal array index and protects it on exhaustion" do
      table = OverflowEdgeTable.new
      expect_raises(IndexError) { table.overflow_at(2_147_483_646_u32) }
      held = table.add_overflow(1_u32, 1, 65_536)
      held.should be_a(UInt32)
      held.should eq(2_147_483_646_u32)
      table.overflow_at(held).should eq({1_u32, 1, 65_536})
      expect_raises(IndexError, "frontend location overflow table is full") do
        table.add_overflow(1_u32, 2, 65_536)
      end
      expect_raises(IndexError) { table.overflow_at(held + 1_u32) }
      table.overflow_at(held).should eq({1_u32, 1, 65_536})
    end

    context "at the boundary of a column overflow" do
      it "preserves the file index when a column overflows" do
        with_frontend_locations do |table|
          location = Crystal::Location.new("a", 1, 65_536)
          table.overflow_at(0_u32).should eq({2_u32, 1, 65_536})
          location.filename.should eq("a")
        end
      end
    end

    context "just past the boundary of one overflow" do
      it "refuses a second slot until it has been assigned" do
        table = Crystal::FrontendLocationTable.new
        table.add_overflow(1_u32, 4_194_304, 1)
        expect_raises(IndexError) { table.overflow_at(1_u32) }
      end
    end
  end

  describe "#overflow_at" do
    it "rejects an index from a different table" do
      table = Crystal::FrontendLocationTable.new
      expect_raises(IndexError) { table.overflow_at(0_u32) }
    end

    context "at the boundary of the last overflow" do
      it "retains full signed compiler coordinates" do
        table = Crystal::FrontendLocationTable.new
        table.add_overflow(1_u32, Int32::MAX, Int32::MAX)
        table.overflow_at(0_u32).should eq({1_u32, Int32::MAX, Int32::MAX})
      end
    end

    context "just past the boundary of two overflows" do
      it "rejects the next slot without disturbing earlier ones" do
        table = Crystal::FrontendLocationTable.new
        table.add_overflow(1_u32, 1, 65_536)
        table.add_overflow(1_u32, 2, 65_536)
        expect_raises(IndexError) { table.overflow_at(2_u32) }
        table.overflow_at(1_u32).should eq({1_u32, 2, 65_536})
      end
    end
  end
end

# Supply the last inline index and the first overflow index with two files.
private class FileIndexEdgeTable < Crystal::FrontendLocationTable
  private OFFSET = 33_554_429_u32

  def append_file(file : String | Crystal::VirtualFile) : UInt32
    super(file) + OFFSET
  end

  def filename_at(index : UInt32) : String | Crystal::VirtualFile | Nil
    super(index - OFFSET) if index >= OFFSET
  end
end

describe Crystal::Location do
  describe ".new" do
    it "preserves a location in another program across a frontend check" do
      held = Crystal::Location.new("outer.cr", 4, 5)
      with_frontend_locations do |table|
        Crystal::Location.new("inner.cr", 4, 5).filename.should eq("inner.cr")
        table.entry_count.should eq(3_u32)
      end
      held.filename.should eq("outer.cr")
    end

    it "keeps the last 25-bit file index readable across the first overflow" do
      with_frontend_locations do
        table = FileIndexEdgeTable.new
        Fiber.current.frontend_location_table = table
        table.entry_count.should eq(2_u32)
        table.filename_at(33_554_431_u32).should be_nil
        held = Crystal::Location.new("last.cr", 4_194_303, 65_535)
        held.bits.should eq(0x7fff_ffff_ffff_ffff_u64)
        held.filename.should eq("last.cr")
        table.file_index("last.cr").should eq(33_554_431_u32)
        table.entry_count.should eq(3_u32)
        expect_raises(IndexError) { table.overflow_at(0_u32) }
        table.filename_at(33_554_432_u32).should be_nil

        first = Crystal::Location.new("overflow.cr", 1, 1)
        first.bits.should eq(0x8000_0000_0000_0000_u64)
        table.entry_count.should eq(5_u32)
        table.overflow_at(0_u32).should eq({33_554_432_u32, 1, 1})
        first.filename.should eq("overflow.cr")
        held.filename.should eq("last.cr")
        held.line_number.should eq(4_194_303)
        held.column_number.should eq(65_535)
        table.file_index("last.cr").should eq(33_554_431_u32)
        table.entry_count.should eq(5_u32)
      end
    end

    context "at the boundary of the inline fields" do
      it "packs the maximum line and column together" do
        with_frontend_locations do |table|
          location = Crystal::Location.new("edge.cr", 4_194_303, 65_535)
          location.filename.should eq("edge.cr")
          table.entry_count.should eq(3_u32)
        end
      end
    end

    context "just past the boundary of the inline fields" do
      it "uses overflow storage and rejects an unallocated slot" do
        with_frontend_locations do |table|
          location = Crystal::Location.new("edge.cr", 4_194_304, 65_536)
          table.entry_count.should eq(4_u32)
          location.filename.should eq("edge.cr")
          expect_raises(IndexError) { table.overflow_at(1_u32) }
        end
      end
    end
  end

  describe "#filename" do
    it "selects the active program's filename" do
      with_frontend_locations { Crystal::Location.new("main.cr", 1, 1).filename.should eq("main.cr") }
    end

    context "at the boundary of the first file" do
      it "distinguishes the first path from an absent path" do
        with_frontend_locations do |table|
          Crystal::Location.new(nil, 1, 1).filename.should be_nil
          table.file_index("a.cr").should eq(2_u32)
        end
      end
    end

    context "just past the boundary of the file table" do
      it "rejects the next unassigned slot" do
        with_frontend_locations do |table|
          index = table.file_index("edge.cr")
          table.filename_at(index + 1_u32).should be_nil
          expect_raises(ArgumentError, "cursor location") { Crystal::Location.parse(":1:1") }
        end
      end
    end
  end

  describe "#line_number" do
    it "reads an ordinary line" do
      with_frontend_locations { Crystal::Location.new("main.cr", 7, 1).line_number.should eq(7) }
    end

    context "at the boundary of packed lines" do
      it "preserves all 22 bits" do
        with_frontend_locations { Crystal::Location.new("f", 4_194_303, 1).line_number.should eq(4_194_303) }
      end
    end

    context "just past the boundary of packed lines" do
      it "preserves the overflow line and refuses a zero cursor line" do
        with_frontend_locations do
          Crystal::Location.new("f", 4_194_304, 1).line_number.should eq(4_194_304)
          expect_raises(ArgumentError, "line must be") { Crystal::Location.parse("f:0:1") }
        end
      end
    end
  end

  describe "#column_number" do
    it "reads an ordinary column" do
      with_frontend_locations { Crystal::Location.new("main.cr", 1, 7).column_number.should eq(7) }
    end

    context "at the boundary of packed columns" do
      it "preserves all 16 bits" do
        with_frontend_locations { Crystal::Location.new("f", 1, 65_535).column_number.should eq(65_535) }
      end
    end

    context "just past the boundary of packed columns" do
      it "preserves the overflow column and refuses a zero cursor column" do
        with_frontend_locations do
          Crystal::Location.new("f", 1, 65_536).column_number.should eq(65_536)
          expect_raises(ArgumentError, "column must be") { Crystal::Location.parse("f:1:0") }
        end
      end
    end
  end

  describe "#==" do
    it "compares locations by their coordinates" do
      with_frontend_locations { Crystal::Location.new("f", 1, 1).should eq(Crystal::Location.new("f", 1, 1)) }
    end

    context "at the boundary of inline equality" do
      it "keeps identical packed coordinates equal" do
        with_frontend_locations { Crystal::Location.new("f", 1, 65_535).should eq(Crystal::Location.new("f", 1, 65_535)) }
      end
    end

    context "just past the boundary of inline equality" do
      it "compares two different overflow slots by value" do
        with_frontend_locations do
          first = Crystal::Location.new("f", 1, 65_536)
          first.should eq(Crystal::Location.new("f", 1, 65_536))
          first.should_not eq(Crystal::Location.new("f", 1, 65_535))
        end
      end
    end
  end

  describe "#hash" do
    it "finds a source coordinate after another file is indexed" do
      with_frontend_locations do
        entries = {Crystal::Location.new("a", 1, 1) => true}
        Crystal::Location.new("b", 1, 1)
        entries[Crystal::Location.new("a", 1, 1)].should be_true
      end
    end

    context "at the boundary of inline keys" do
      it "retrieves the last inline coordinate" do
        with_frontend_locations do
          entries = {Crystal::Location.new("f", 1, 65_535) => true}
          entries[Crystal::Location.new("f", 1, 65_535)].should be_true
        end
      end
    end

    context "just past the boundary of inline keys" do
      it "retrieves the same overflow coordinate and rejects the preceding key" do
        with_frontend_locations do
          entries = {Crystal::Location.new("f", 1, 65_536) => true}
          entries[Crystal::Location.new("f", 1, 65_536)].should be_true
          expect_raises(KeyError) { entries[Crystal::Location.new("f", 1, 65_535)] }
        end
      end
    end
  end
end
