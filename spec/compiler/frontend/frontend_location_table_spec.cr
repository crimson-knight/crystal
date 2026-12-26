require "../spec_helper"
require "../../../src/compiler/crystal/frontend/frontend_location_table"

private def with_frontend_locations(&block : Crystal::FrontendLocationTable -> Nil) : Nil
  Crystal::FrontendLocationTable.new.with_active(&block)
end

# Model an Int32-sized table with just its final slot backed by storage.
private class OverflowEdgeTable < Crystal::FrontendLocationTable
  private LAST_SLOT = 2_147_483_646_u32

  @[Override]
  protected def overflow_count : UInt32
    LAST_SLOT + super
  end

  @[Override]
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
    it "keeps signed locations through the exact append that grows the overflow array" do
      with_frontend_locations do |table|
        list_of_overflows = table.@list_of_overflows
        held = Crystal::Location.new(nil, Int32::MIN, -1)
        capacity = list_of_overflows.@capacity
        (capacity - list_of_overflows.size).times do
          table.add_overflow(1_u32, 1, -1)
        end
        expect_raises(IndexError, "Index out of bounds") { table.overflow_at(capacity.to_u32) }

        trigger = Crystal::Location.new(nil, -1, Int32::MIN)
        list_of_overflows.@capacity.should be > capacity
        table.overflow_at(capacity.to_u32).should eq({1_u32, -1, Int32::MIN})
        trigger.column_number.should eq(Int32::MIN)
        held.filename.should be_nil
        held.line_number.should eq(Int32::MIN)
        held.column_number.should eq(-1)
        table.entry_count.should eq(capacity.to_u32 + 3_u32)
      end
    end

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
      expect_raises(IndexError, "Index out of bounds") { table.overflow_at(2_147_483_646_u32) }
      held = table.add_overflow(1_u32, 1, 65_536)
      held.should be_a(UInt32)
      held.should eq(2_147_483_646_u32)
      table.overflow_at(held).should eq({1_u32, 1, 65_536})
      expect_raises(IndexError, "frontend location overflow table is full") do
        table.add_overflow(1_u32, 2, 65_536)
      end
      expect_raises(IndexError, "Index out of bounds") { table.overflow_at(held + 1_u32) }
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
        expect_raises(IndexError, "Index out of bounds") { table.overflow_at(1_u32) }
      end
    end
  end

  describe "#overflow_at" do
    it "rejects an index from a different table" do
      table = Crystal::FrontendLocationTable.new
      expect_raises(IndexError, "Index out of bounds") { table.overflow_at(0_u32) }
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
        expect_raises(IndexError, "Index out of bounds") { table.overflow_at(2_u32) }
        table.overflow_at(1_u32).should eq({1_u32, 2, 65_536})
      end
    end
  end
end

# Supply a logical start index with a small array backing the real entries.
private class OffsetFilenameTable < Crystal::FrontendLocationTable
  def initialize(@offset : UInt32)
  end

  @[Override]
  protected def file_count : UInt32
    @offset + super
  end

  @[Override]
  def filename_at(index : UInt32) : String | Crystal::VirtualFile | Nil
    super(index - @offset) if index >= @offset
  end
end

private def frontend_expansion(call_site : Crystal::Location) : Crystal::VirtualFile
  definition = Crystal::Macro.new("example", [] of Crystal::Arg, Crystal::Nop.new)
  Crystal::VirtualFile.new(definition, "42", call_site)
end

describe Crystal::FrontendLocationTable do
  describe "#file_index" do
    it "reuses a path after an intervening macro registration" do
      with_frontend_locations do |table|
        held = Crystal::Location.new("app.cr", 1, 1)
        expansion = frontend_expansion(held)
        table.file_index("app.cr").should eq(2_u32)
        table.filename_at(3_u32).should be(expansion)
        table.entry_count.should eq(4_u32)
      end
    end

    context "at the boundary of filename capacity" do
      it "retains the original path through the exact append that grows the array" do
        table = Crystal::FrontendLocationTable.new
        files = table.@list_of_files
        first = "first.cr"
        held = table.file_index(first)
        held.should eq(2_u32)
        table.file_index(first).should eq(held)
        capacity = files.@capacity
        (capacity - files.size).times do
          table.file_index("path-#{files.size}.cr")
        end
        table.entry_count.should eq(capacity.to_u32)
        table.filename_at(capacity.to_u32).should be_nil

        trigger = table.file_index("trigger.cr")
        trigger.should eq(capacity.to_u32)
        files.@capacity.should be > capacity
        table.filename_at(trigger).should eq("trigger.cr")
        table.filename_at(held).should eq(first)
        copy = String.new(first.to_slice)
        copy.same?(first).should be_false
        table.file_index(copy).should eq(held)
        table.entry_count.should eq(trigger + 1_u32)
      end
    end

    context "just past the boundary of file slots" do
      it "keeps the last index and refuses a repeated name after a failed append" do
        table = OffsetFilenameTable.new(2_147_483_644_u32)
        table.with_active do
          table.filename_at(2_147_483_646_u32).should be_nil
          held = Crystal::Location.new("last.cr", 7, 3)
          table.file_index("last.cr").should eq(2_147_483_646_u32)
          table.filename_at(2_147_483_646_u32).should eq("last.cr")
          table.entry_count.should eq(4_u32)
          refused = "extra.cr"
          2.times do
            expect_raises(IndexError, "frontend location file table is full") { table.file_index(refused) }
            table.filename_at(2_147_483_647_u32).should be_nil
            held.filename.should eq("last.cr")
            table.entry_count.should eq(4_u32)
          end
          expect_raises(IndexError, "frontend location file table is full") { frontend_expansion(held) }
          table.file_index("last.cr").should eq(2_147_483_646_u32)
          held.filename.should eq("last.cr")
          table.entry_count.should eq(4_u32)
        end
      end
    end
  end

  describe "#with_active" do
    it "isolates an overlapping process index with a native line shift" do
      path = "native-location-shift.cr"
      native = Crystal::Location.new(path, 3, 2)
      earlier = Crystal::Location.start_new_version(path)
      index = earlier[0]
      Crystal::Location.shift_lines(earlier, Crystal::Location::LineShift.new([{1, 7}]))
      native.line_number.should eq(10)
      table = OffsetFilenameTable.new(index - 2_u32)
      table.with_active do
        table.file_index("frontend.cr").should eq(index)
        Crystal::Location.new("frontend.cr", 3, 2).line_number.should eq(3)
        Crystal::Location.new("frontend.cr", 3, 65_536).line_number.should eq(3)
      end
      native.filename.should eq(path)
      native.line_number.should eq(10)
    end

    context "just past the boundary of a nested check that raises" do
      it "restores a parsed node and macro location after a nested check raises" do
        before = Crystal::Location.tables
        outer = Crystal::FrontendLocationTable.new
        Fiber.current.frontend_location_table.should be_nil
        result = outer.with_active do |active|
          active.should be(outer)
          parser = Crystal::Parser.new("42")
          parser.filename = "outer.cr"
          node = parser.parse
          site = node.location || fail "expected a parsed location"
          expansion = frontend_expansion(site)
          held = Crystal::Location.new(expansion, 6, 65_536)
          held.original_filename.should eq("outer.cr")
          count = outer.entry_count
          expect_raises(ArgumentError, "inner check failed") do
            Crystal::FrontendLocationTable.new.with_active do
              site_inside = Crystal::Location.new("inner.cr", 1, 1)
              file = frontend_expansion(site_inside)
              file.file_index.should eq(expansion.file_index)
              inner = Crystal::Location.new(file, 7, 65_537)
              inner.bits.should eq(held.bits)
              inner.original_filename.should eq("inner.cr")
              inner.column_number.should eq(65_537)
              raise ArgumentError.new("inner check failed")
            end
          end
          Fiber.current.frontend_location_table.should be(outer)
          outer.entry_count.should eq(count)
          held.filename.should be(expansion)
          held.column_number.should eq(65_536)
          held.original_filename.should eq("outer.cr")
          site.filename.should eq("outer.cr")
        end
        result.should be_nil
        Fiber.current.frontend_location_table.should be_nil
        after = Crystal::Location.tables
        after.list_of_files.size.should eq(before.list_of_files.size)
        after.list_of_overflows.size.should eq(before.list_of_overflows.size)
        after.line_shift_by_file_index.size.should eq(before.line_shift_by_file_index.size)
      end
    end

    context "at the boundary of a checking fiber switch" do
      it "keeps two checking fibers isolated at the same packed coordinates" do
        with_frontend_locations do |table|
          held = Crystal::Location.new("first.cr", 2, 65_536)
          ready = Channel(Crystal::FrontendLocationTable?).new
          resume = Channel(Nil).new
          result = Channel(String | Crystal::VirtualFile | Nil).new
          spawn do
            ready.send(Fiber.current.frontend_location_table)
            with_frontend_locations do |other|
              second = Crystal::Location.new("second.cr", 2, 65_536)
              ready.send(other)
              resume.receive
              result.send(second.filename)
            end
          end
          initial = ready.receive
          active = ready.receive
          current = Fiber.current.frontend_location_table
          first_name = held.filename
          resume.send(nil)
          second_name = result.receive
          initial.should be_nil
          active.should_not be(table)
          current.should be(table)
          first_name.should eq("first.cr")
          second_name.should eq("second.cr")
        end
      end
    end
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
      table = OffsetFilenameTable.new(33_554_429_u32)
      table.with_active do
        table.entry_count.should eq(2_u32)
        table.filename_at(33_554_431_u32).should be_nil
        held = Crystal::Location.new("last.cr", 4_194_303, 65_535)
        held.bits.should eq(0x7fff_ffff_ffff_ffff_u64)
        held.filename.should eq("last.cr")
        table.file_index("last.cr").should eq(33_554_431_u32)
        table.entry_count.should eq(3_u32)
        expect_raises(IndexError, "Index out of bounds") { table.overflow_at(0_u32) }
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
          expect_raises(IndexError, "Index out of bounds") { table.overflow_at(1_u32) }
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
          sizeof(Crystal::Location).should eq(8)
          Crystal::Location.from_bits?(0_u64).should be_nil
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
          expect_raises(ArgumentError, "cursor location must be file:line:column") { Crystal::Location.parse(":1:1") }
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
          expect_raises(ArgumentError, "line must be a positive integer, not 0") { Crystal::Location.parse("f:0:1") }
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
          expect_raises(ArgumentError, "column must be a positive integer, not 0") { Crystal::Location.parse("f:1:0") }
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
          expect_raises(KeyError, "Missing hash key: f:1:65535") { entries[Crystal::Location.new("f", 1, 65_535)] }
        end
      end
    end
  end
end
