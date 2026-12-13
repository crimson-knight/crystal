require "../../spec_helper"
require "crystal/dwarf/backtraces"

private def write_uleb128(io : IO, value : UInt32) : Nil
  loop do
    byte = (value & 0x7f_u32).to_u8
    value >>= 7
    byte |= 0x80_u8 if value != 0
    io.write_byte(byte)
    break if value == 0
  end
end

private def write_abbrev_entry(io : IO, code : UInt32, tag : UInt32, has_children : Bool,
                               list_of_attributes : Array({UInt32, UInt32})) : Nil
  write_uleb128(io, code)
  write_uleb128(io, tag)
  io.write_byte(has_children ? 1_u8 : 0_u8)
  list_of_attributes.each do |(at, form)|
    write_uleb128(io, at)
    write_uleb128(io, form)
  end
  write_uleb128(io, 0_u32)
  write_uleb128(io, 0_u32)
end

private def write_dwarf4_cu(body : Bytes, address_size : UInt8 = sizeof(LibC::SizeT).to_u8) : Bytes
  io = IO::Memory.new
  unit_length = (2 + 4 + 1 + body.bytesize).to_u32
  io.write_bytes(unit_length, IO::ByteFormat::SystemEndian)
  io.write_bytes(4_u16, IO::ByteFormat::SystemEndian) # DWARF v4
  io.write_bytes(0_u32, IO::ByteFormat::SystemEndian) # debug_abbrev_offset
  io.write_byte(address_size)
  io.write(body)
  io.to_slice
end

private def write_dwarf5_cu(body : Bytes, address_size : UInt8 = sizeof(LibC::SizeT).to_u8) : Bytes
  io = IO::Memory.new
  unit_length = (2 + 1 + 1 + 4 + body.bytesize).to_u32
  io.write_bytes(unit_length, IO::ByteFormat::SystemEndian)
  io.write_bytes(5_u16, IO::ByteFormat::SystemEndian) # DWARF v5
  io.write_byte(Crystal::DWARF::DW_UT_compile.to_u8)
  io.write_byte(address_size)
  io.write_bytes(0_u32, IO::ByteFormat::SystemEndian) # debug_abbrev_offset
  io.write(body)
  io.to_slice
end

private def write_addr(io : IO, address : LibC::SizeT) : Nil
  io.write_bytes(address, IO::ByteFormat::SystemEndian)
end

describe Crystal::DWARF::Backtraces do
  describe "#lookup_function_name" do
    it "resolves DWARF 4 subprograms across string/strp, addr/offset high_pc, reversed order, indirect forms, and skipped attributes" do
      debug_str = "ignored\0from_strp\0from_indirect\0".to_slice

      abbrev_io = IO::Memory.new
      # Abbrev 1: compile_unit (no attributes we care about)
      write_abbrev_entry(abbrev_io, 1_u32, Crystal::DWARF::DW_TAG_compile_unit.to_u32, true, [
        {Crystal::DWARF::DW_AT_name.to_u32, Crystal::DWARF::DW_FORM_string},
      ])
      # Abbrev 2: subprogram with inline string, skipped exprloc & flag_present, addr low_pc, data4 high_pc offset
      write_abbrev_entry(abbrev_io, 2_u32, Crystal::DWARF::DW_TAG_subprogram.to_u32, false, [
        {Crystal::DWARF::DW_AT_external.to_u32, Crystal::DWARF::DW_FORM_flag_present},
        {Crystal::DWARF::DW_AT_frame_base.to_u32, Crystal::DWARF::DW_FORM_exprloc},
        {Crystal::DWARF::DW_AT_low_pc.to_u32, Crystal::DWARF::DW_FORM_addr},
        {Crystal::DWARF::DW_AT_high_pc.to_u32, Crystal::DWARF::DW_FORM_data4},
        {Crystal::DWARF::DW_AT_name.to_u32, Crystal::DWARF::DW_FORM_string},
      ])
      # Abbrev 3: subprogram with high_pc offset BEFORE low_pc and strp name
      write_abbrev_entry(abbrev_io, 3_u32, Crystal::DWARF::DW_TAG_subprogram.to_u32, false, [
        {Crystal::DWARF::DW_AT_high_pc.to_u32, Crystal::DWARF::DW_FORM_data2},
        {Crystal::DWARF::DW_AT_low_pc.to_u32, Crystal::DWARF::DW_FORM_addr},
        {Crystal::DWARF::DW_AT_name.to_u32, Crystal::DWARF::DW_FORM_strp},
      ])
      # Abbrev 4: subprogram with DW_FORM_indirect wrapping addr high_pc and strp name
      write_abbrev_entry(abbrev_io, 4_u32, Crystal::DWARF::DW_TAG_subprogram.to_u32, false, [
        {Crystal::DWARF::DW_AT_low_pc.to_u32, Crystal::DWARF::DW_FORM_indirect},
        {Crystal::DWARF::DW_AT_high_pc.to_u32, Crystal::DWARF::DW_FORM_indirect},
        {Crystal::DWARF::DW_AT_name.to_u32, Crystal::DWARF::DW_FORM_indirect},
      ])
      write_uleb128(abbrev_io, 0_u32)

      body_io = IO::Memory.new
      # DIE 1: compile_unit
      write_uleb128(body_io, 1_u32)
      body_io.write("unit.cr\0".to_slice)

      # DIE 2: inline_fn [0x1000, 0x1020)
      write_uleb128(body_io, 2_u32)
      write_uleb128(body_io, 2_u32) # exprloc length 2
      body_io.write(Bytes[0x56, 0x00])
      write_addr(body_io, LibC::SizeT.new(0x1000))
      body_io.write_bytes(0x20_u32, IO::ByteFormat::SystemEndian)
      body_io.write("inline_fn\0".to_slice)

      # DIE 3: from_strp [0x2000, 0x2010) with high_pc before low_pc
      write_uleb128(body_io, 3_u32)
      body_io.write_bytes(0x10_u16, IO::ByteFormat::SystemEndian)
      write_addr(body_io, LibC::SizeT.new(0x2000))
      body_io.write_bytes(8_u32, IO::ByteFormat::SystemEndian) # offset of "from_strp"

      # DIE 4: from_indirect [0x3000, 0x3040)
      write_uleb128(body_io, 4_u32)
      write_uleb128(body_io, Crystal::DWARF::DW_FORM_addr)
      write_addr(body_io, LibC::SizeT.new(0x3000))
      write_uleb128(body_io, Crystal::DWARF::DW_FORM_addr)
      write_addr(body_io, LibC::SizeT.new(0x3040))
      write_uleb128(body_io, Crystal::DWARF::DW_FORM_strp)
      body_io.write_bytes(18_u32, IO::ByteFormat::SystemEndian) # offset of "from_indirect"

      write_uleb128(body_io, 0_u32) # end children

      backtraces = Crystal::DWARF::Backtraces.new
      backtraces.debug_abbrev = abbrev_io.to_slice
      backtraces.debug_info = write_dwarf4_cu(body_io.to_slice)
      backtraces.debug_str = debug_str
      backtraces.build_caches

      # Boundary checks for inline_fn [0x1000, 0x1020)
      backtraces.lookup_function_name(0x0fff).should be_nil
      backtraces.lookup_function_name(0x1000).should eq("inline_fn".to_slice)
      backtraces.lookup_function_name(0x101f).should eq("inline_fn".to_slice)
      backtraces.lookup_function_name(0x1020).should be_nil

      # Boundary checks for from_strp [0x2000, 0x2010)
      backtraces.lookup_function_name(0x1fff).should be_nil
      backtraces.lookup_function_name(0x2000).should eq("from_strp".to_slice)
      backtraces.lookup_function_name(0x200f).should eq("from_strp".to_slice)
      backtraces.lookup_function_name(0x2010).should be_nil

      # Boundary checks for from_indirect [0x3000, 0x3040)
      backtraces.lookup_function_name(0x2fff).should be_nil
      backtraces.lookup_function_name(0x3000).should eq("from_indirect".to_slice)
      backtraces.lookup_function_name(0x303f).should eq("from_indirect".to_slice)
      backtraces.lookup_function_name(0x3040).should be_nil
    end

    it "resolves DWARF 5 addrx1 and strx1 attributes via addr_base and str_offsets_base" do
      address_size = sizeof(LibC::SizeT).to_u8
      debug_str = "zero\0dwarf5_fn\0".to_slice

      # .debug_addr v5 header (length 4, version 2, addr_size 1, seg_size 1) => base = 8
      addr_io = IO::Memory.new
      addr_io.write_bytes((2 + 1 + 1 + address_size * 2).to_u32, IO::ByteFormat::SystemEndian)
      addr_io.write_bytes(5_u16, IO::ByteFormat::SystemEndian)
      addr_io.write_byte(address_size)
      addr_io.write_byte(0_u8)
      write_addr(addr_io, LibC::SizeT.new(0x4000))
      write_addr(addr_io, LibC::SizeT.new(0x4030))

      # .debug_str_offsets v5 header (length 4, version 2, padding 2) => base = 8
      str_offsets_io = IO::Memory.new
      str_offsets_io.write_bytes((2 + 2 + 4 * 2).to_u32, IO::ByteFormat::SystemEndian)
      str_offsets_io.write_bytes(5_u16, IO::ByteFormat::SystemEndian)
      str_offsets_io.write_bytes(0_u16, IO::ByteFormat::SystemEndian)
      str_offsets_io.write_bytes(0_u32, IO::ByteFormat::SystemEndian)
      str_offsets_io.write_bytes(5_u32, IO::ByteFormat::SystemEndian) # "dwarf5_fn"

      abbrev_io = IO::Memory.new
      write_abbrev_entry(abbrev_io, 1_u32, Crystal::DWARF::DW_TAG_compile_unit.to_u32, true, [
        {Crystal::DWARF::DW_AT_addr_base.to_u32, Crystal::DWARF::DW_FORM_sec_offset},
        {Crystal::DWARF::DW_AT_str_offsets_base.to_u32, Crystal::DWARF::DW_FORM_sec_offset},
      ])
      write_abbrev_entry(abbrev_io, 2_u32, Crystal::DWARF::DW_TAG_subprogram.to_u32, false, [
        {Crystal::DWARF::DW_AT_low_pc.to_u32, Crystal::DWARF::DW_FORM_addrx1},
        {Crystal::DWARF::DW_AT_high_pc.to_u32, Crystal::DWARF::DW_FORM_addrx1},
        {Crystal::DWARF::DW_AT_name.to_u32, Crystal::DWARF::DW_FORM_strx1},
      ])
      write_uleb128(abbrev_io, 0_u32)

      body_io = IO::Memory.new
      write_uleb128(body_io, 1_u32)
      body_io.write_bytes(8_u32, IO::ByteFormat::SystemEndian) # addr_base
      body_io.write_bytes(8_u32, IO::ByteFormat::SystemEndian) # str_offsets_base

      write_uleb128(body_io, 2_u32)
      body_io.write_byte(0_u8) # low_pc -> 0x4000
      body_io.write_byte(1_u8) # high_pc -> 0x4030
      body_io.write_byte(1_u8) # name -> "dwarf5_fn"
      write_uleb128(body_io, 0_u32)

      backtraces = Crystal::DWARF::Backtraces.new
      backtraces.debug_abbrev = abbrev_io.to_slice
      backtraces.debug_info = write_dwarf5_cu(body_io.to_slice, address_size)
      backtraces.debug_str = debug_str
      backtraces.debug_addr = addr_io.to_slice
      backtraces.debug_str_offsets = str_offsets_io.to_slice
      backtraces.build_caches

      backtraces.lookup_function_name(0x3fff).should be_nil
      backtraces.lookup_function_name(0x4000).should eq("dwarf5_fn".to_slice)
      backtraces.lookup_function_name(0x402f).should eq("dwarf5_fn".to_slice)
      backtraces.lookup_function_name(0x4030).should be_nil
    end

    {% if flag?(:bits64) %}
      it "resolves a subprogram with a DW_FORM_udata high_pc offset above UInt32::MAX" do
        abbrev_io = IO::Memory.new
        write_abbrev_entry(abbrev_io, 1_u32, Crystal::DWARF::DW_TAG_subprogram.to_u32, false, [
          {Crystal::DWARF::DW_AT_low_pc.to_u32, Crystal::DWARF::DW_FORM_addr},
          {Crystal::DWARF::DW_AT_high_pc.to_u32, Crystal::DWARF::DW_FORM_udata},
          {Crystal::DWARF::DW_AT_name.to_u32, Crystal::DWARF::DW_FORM_string},
        ])
        write_uleb128(abbrev_io, 0_u32)

        body_io = IO::Memory.new
        write_uleb128(body_io, 1_u32)
        write_addr(body_io, LibC::SizeT.new(0x1000))
        # ULEB128 encoding of UInt32::MAX + 1 (0x1_0000_0000)
        body_io.write(Bytes[0x80, 0x80, 0x80, 0x80, 0x10])
        body_io.write("wide_udata_fn\0".to_slice)

        backtraces = Crystal::DWARF::Backtraces.new
        backtraces.debug_abbrev = abbrev_io.to_slice
        backtraces.debug_info = write_dwarf4_cu(body_io.to_slice)
        backtraces.build_caches

        wide_end = 0x1000_u64 + UInt32::MAX.to_u64 + 1_u64
        backtraces.lookup_function_name(0x0fff_u64).should be_nil
        backtraces.lookup_function_name(0x1000_u64).should eq("wide_udata_fn".to_slice)
        backtraces.lookup_function_name(wide_end - 1_u64).should eq("wide_udata_fn".to_slice)
        backtraces.lookup_function_name(wide_end).should be_nil
      end
    {% end %}

    it "handles final address calculation at LibC::SizeT::MAX and rejects overflow" do
      write_uleb128_u64 = ->(io : IO, value : UInt64) do
        loop do
          byte = (value & 0x7f_u64).to_u8
          value >>= 7
          byte |= 0x80_u8 if value != 0
          io.write_byte(byte)
          break if value == 0
        end
      end

      build_udata_subprogram = ->(low_pc : LibC::SizeT, high_pc_offset : UInt64, name : String) do
        abbrev_io = IO::Memory.new
        write_abbrev_entry(abbrev_io, 1_u32, Crystal::DWARF::DW_TAG_subprogram.to_u32, false, [
          {Crystal::DWARF::DW_AT_low_pc.to_u32, Crystal::DWARF::DW_FORM_addr},
          {Crystal::DWARF::DW_AT_high_pc.to_u32, Crystal::DWARF::DW_FORM_udata},
          {Crystal::DWARF::DW_AT_name.to_u32, Crystal::DWARF::DW_FORM_string},
        ])
        write_uleb128(abbrev_io, 0_u32)

        body_io = IO::Memory.new
        write_uleb128(body_io, 1_u32)
        write_addr(body_io, low_pc)
        write_uleb128_u64.call(body_io, high_pc_offset)
        body_io.write(name.to_slice)
        body_io.write_byte(0_u8)

        backtraces = Crystal::DWARF::Backtraces.new
        backtraces.debug_abbrev = abbrev_io.to_slice
        backtraces.debug_info = write_dwarf4_cu(body_io.to_slice)
        backtraces
      end

      # Largest representable final PC: low_pc + offset == LibC::SizeT::MAX
      max_valid = build_udata_subprogram.call(LibC::SizeT.new(0x1000), LibC::SizeT::MAX.to_u64 - 0x1000_u64, "max_pc_fn")
      max_valid.build_caches
      max_valid.lookup_function_name(LibC::SizeT.new(0x0fff)).should be_nil
      max_valid.lookup_function_name(LibC::SizeT.new(0x1000)).should eq("max_pc_fn".to_slice)
      max_valid.lookup_function_name(LibC::SizeT::MAX - 1).should eq("max_pc_fn".to_slice)
      max_valid.lookup_function_name(LibC::SizeT::MAX).should be_nil

      # First overflowing addition: 1 + LibC::SizeT::MAX overflows LibC::SizeT
      overflow_add = build_udata_subprogram.call(LibC::SizeT.new(1), LibC::SizeT::MAX.to_u64, "overflow_add_fn")
      expect_raises(OverflowError, "Arithmetic overflow") { overflow_add.build_caches }

      {% unless flag?(:bits64) %}
        # 32-bit native-width conversion overflow: UInt32::MAX + 1 does not fit in 32-bit LibC::SizeT
        overflow_narrow = build_udata_subprogram.call(LibC::SizeT.new(0), UInt32::MAX.to_u64 + 1_u64, "overflow_narrow_fn")
        expect_raises(OverflowError, "Arithmetic overflow") { overflow_narrow.build_caches }
      {% end %}
    end

    it "sizes the function-name table for dense compact DWARF 5 subprograms" do
      address_size = sizeof(LibC::SizeT).to_u8
      # 700 compact 6-byte entries (~4.2 KiB debug_info) exceed the old page-rounded
      # debug_info.bytesize tuple capacity on both 4 KiB (341 tuples) and 16 KiB (682 tuples) pages.
      entry_count = 700

      debug_str = "dense_fn\0".to_slice

      str_offsets_io = IO::Memory.new
      str_offsets_io.write_bytes(8_u32, IO::ByteFormat::SystemEndian) # unit_length: version(2) + padding(2) + 1*u32(4)
      str_offsets_io.write_bytes(5_u16, IO::ByteFormat::SystemEndian)
      str_offsets_io.write_bytes(0_u16, IO::ByteFormat::SystemEndian)
      str_offsets_io.write_bytes(0_u32, IO::ByteFormat::SystemEndian) # index 0 -> "dense_fn"

      addr_io = IO::Memory.new
      addr_payload_size = 4_u32 + entry_count.to_u32 * address_size.to_u32
      addr_io.write_bytes(addr_payload_size, IO::ByteFormat::SystemEndian)
      addr_io.write_bytes(5_u16, IO::ByteFormat::SystemEndian)
      addr_io.write_byte(address_size)
      addr_io.write_byte(0_u8)
      entry_count.times do |i|
        write_addr(addr_io, LibC::SizeT.new(0x10000 + i * 0x20))
      end

      abbrev_io = IO::Memory.new
      write_abbrev_entry(abbrev_io, 1_u32, Crystal::DWARF::DW_TAG_compile_unit.to_u32, true, [
        {Crystal::DWARF::DW_AT_addr_base.to_u32, Crystal::DWARF::DW_FORM_sec_offset},
        {Crystal::DWARF::DW_AT_str_offsets_base.to_u32, Crystal::DWARF::DW_FORM_sec_offset},
      ])
      write_abbrev_entry(abbrev_io, 2_u32, Crystal::DWARF::DW_TAG_subprogram.to_u32, false, [
        {Crystal::DWARF::DW_AT_low_pc.to_u32, Crystal::DWARF::DW_FORM_addrx2},
        {Crystal::DWARF::DW_AT_high_pc.to_u32, Crystal::DWARF::DW_FORM_data1},
        {Crystal::DWARF::DW_AT_name.to_u32, Crystal::DWARF::DW_FORM_indirect},
      ])
      write_uleb128(abbrev_io, 0_u32)

      body_io = IO::Memory.new
      write_uleb128(body_io, 1_u32)
      body_io.write_bytes(8_u32, IO::ByteFormat::SystemEndian) # addr_base
      body_io.write_bytes(8_u32, IO::ByteFormat::SystemEndian) # str_offsets_base
      entry_count.times do |i|
        write_uleb128(body_io, 2_u32)
        body_io.write_bytes(i.to_u16, IO::ByteFormat::SystemEndian)
        body_io.write_byte(0x10_u8)
        write_uleb128(body_io, Crystal::DWARF::DW_FORM_strx1)
        body_io.write_byte(0_u8)
      end
      write_uleb128(body_io, 0_u32)

      backtraces = Crystal::DWARF::Backtraces.new
      backtraces.debug_abbrev = abbrev_io.to_slice
      backtraces.debug_info = write_dwarf5_cu(body_io.to_slice, address_size)
      backtraces.debug_str = debug_str
      backtraces.debug_addr = addr_io.to_slice
      backtraces.debug_str_offsets = str_offsets_io.to_slice
      backtraces.build_caches

      backtraces.lookup_function_name(0x10000).should eq("dense_fn".to_slice)
      last_low = 0x10000 + (entry_count - 1) * 0x20
      backtraces.lookup_function_name(last_low).should eq("dense_fn".to_slice)
      backtraces.lookup_function_name(last_low + 0x0f).should eq("dense_fn".to_slice)
      backtraces.lookup_function_name(last_low + 0x10).should be_nil
    end

    it "consumes inline SLEB128 payload for indirect DW_FORM_implicit_const and rejects truncated payload" do
      abbrev_io = IO::Memory.new
      write_abbrev_entry(abbrev_io, 1_u32, Crystal::DWARF::DW_TAG_subprogram.to_u32, false, [
        {Crystal::DWARF::DW_AT_decl_line.to_u32, Crystal::DWARF::DW_FORM_indirect},
        {Crystal::DWARF::DW_AT_low_pc.to_u32, Crystal::DWARF::DW_FORM_indirect},
        {Crystal::DWARF::DW_AT_high_pc.to_u32, Crystal::DWARF::DW_FORM_data1},
        {Crystal::DWARF::DW_AT_name.to_u32, Crystal::DWARF::DW_FORM_string},
      ])
      write_uleb128(abbrev_io, 0_u32)

      # Valid indirect DW_FORM_implicit_const (SLEB128 -1000 = [0x98, 0x78]) right before low_pc
      body_io = IO::Memory.new
      write_uleb128(body_io, 1_u32)
      write_uleb128(body_io, Crystal::DWARF::DW_FORM_implicit_const)
      body_io.write(Bytes[0x98, 0x78])
      write_uleb128(body_io, Crystal::DWARF::DW_FORM_addr)
      write_addr(body_io, LibC::SizeT.new(0x5000))
      body_io.write_byte(0x40_u8)
      body_io.write("after_implicit_fn\0".to_slice)

      backtraces = Crystal::DWARF::Backtraces.new
      backtraces.debug_abbrev = abbrev_io.to_slice
      backtraces.debug_info = write_dwarf4_cu(body_io.to_slice)
      backtraces.build_caches

      backtraces.lookup_function_name(0x4fff).should be_nil
      backtraces.lookup_function_name(0x5000).should eq("after_implicit_fn".to_slice)
      backtraces.lookup_function_name(0x503f).should eq("after_implicit_fn".to_slice)
      backtraces.lookup_function_name(0x5040).should be_nil

      # Truncated indirect DW_FORM_implicit_const SLEB128 payload raises IO::EOFError
      trunc_io = IO::Memory.new
      write_uleb128(trunc_io, 1_u32)
      write_uleb128(trunc_io, Crystal::DWARF::DW_FORM_implicit_const)
      trunc_io.write_byte(0x80_u8) # unterminated SLEB128

      trunc_bt = Crystal::DWARF::Backtraces.new
      trunc_bt.debug_abbrev = abbrev_io.to_slice
      trunc_bt.debug_info = write_dwarf4_cu(trunc_io.to_slice)
      expect_raises(IO::EOFError, "End of file reached") { trunc_bt.build_caches }
    end

    it "clears cached function names when rebuilt with an empty compilation unit" do
      abbrev_io = IO::Memory.new
      write_abbrev_entry(abbrev_io, 1_u32, Crystal::DWARF::DW_TAG_subprogram.to_u32, false, [
        {Crystal::DWARF::DW_AT_low_pc.to_u32, Crystal::DWARF::DW_FORM_addr},
        {Crystal::DWARF::DW_AT_high_pc.to_u32, Crystal::DWARF::DW_FORM_data1},
        {Crystal::DWARF::DW_AT_name.to_u32, Crystal::DWARF::DW_FORM_string},
      ])
      write_uleb128(abbrev_io, 0_u32)

      populated_body = IO::Memory.new
      write_uleb128(populated_body, 1_u32)
      write_addr(populated_body, LibC::SizeT.new(0x6000))
      populated_body.write_byte(0x20_u8)
      populated_body.write("first_fn\0".to_slice)

      backtraces = Crystal::DWARF::Backtraces.new
      backtraces.debug_abbrev = abbrev_io.to_slice
      backtraces.debug_info = write_dwarf4_cu(populated_body.to_slice)
      backtraces.build_caches
      backtraces.lookup_function_name(0x6000).should eq("first_fn".to_slice)

      # Rebuild on the same Backtraces instance with a valid CU containing zero eligible subprograms.
      empty_body = IO::Memory.new
      write_uleb128(empty_body, 0_u32)
      backtraces.debug_info = write_dwarf4_cu(empty_body.to_slice)
      backtraces.build_caches
      backtraces.lookup_function_name(0x6000).should be_nil
    end
  end

  describe "Crystal::DWARF::Info#read_uint64_attribute" do
    it "decodes UInt32::MAX, UInt32::MAX + 1, and UInt64::MAX without truncation and rejects overflow/truncation" do
      valid = IO::Memory.new
      valid.write(Bytes[0xff, 0xff, 0xff, 0xff, 0x0f])                               # UInt32::MAX
      valid.write(Bytes[0x80, 0x80, 0x80, 0x80, 0x10])                               # UInt32::MAX + 1
      valid.write(Bytes[0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x01]) # UInt64::MAX

      info = Crystal::DWARF::Info.new(false, sizeof(LibC::SizeT).to_u8, 0_u64, valid.to_slice, 4_u16, 0_u8, 0_u64, 0_u64, 0_u64)
      info.read_uint64_attribute(Crystal::DWARF::DW_FORM_udata).should eq(UInt32::MAX.to_u64)
      info.read_uint64_attribute(Crystal::DWARF::DW_FORM_udata).should eq(UInt32::MAX.to_u64 + 1_u64)
      info.read_uint64_attribute(Crystal::DWARF::DW_FORM_udata).should eq(UInt64::MAX)

      overflow_bytes = Bytes[0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x02]
      overflow_info = Crystal::DWARF::Info.new(false, sizeof(LibC::SizeT).to_u8, 0_u64, overflow_bytes, 4_u16, 0_u8, 0_u64, 0_u64, 0_u64)
      expect_raises(OverflowError, "ULEB128 value overflows UInt64") do
        overflow_info.read_uint64_attribute(Crystal::DWARF::DW_FORM_udata)
      end

      empty_info = Crystal::DWARF::Info.new(false, sizeof(LibC::SizeT).to_u8, 0_u64, Bytes.empty, 4_u16, 0_u8, 0_u64, 0_u64, 0_u64)
      expect_raises(IO::EOFError, "End of file reached") do
        empty_info.read_uint64_attribute(Crystal::DWARF::DW_FORM_udata)
      end

      truncated_info = Crystal::DWARF::Info.new(false, sizeof(LibC::SizeT).to_u8, 0_u64, Bytes[0x80], 4_u16, 0_u8, 0_u64, 0_u64, 0_u64)
      expect_raises(IO::EOFError, "End of file reached") do
        truncated_info.read_uint64_attribute(Crystal::DWARF::DW_FORM_udata)
      end

      data16_valid = IO::Memory.new
      data16_valid.write_bytes(UInt64::MAX.to_u128, IO::ByteFormat::SystemEndian)
      data16_valid_info = Crystal::DWARF::Info.new(false, sizeof(LibC::SizeT).to_u8, 0_u64, data16_valid.to_slice, 4_u16, 0_u8, 0_u64, 0_u64, 0_u64)
      data16_valid_info.read_uint64_attribute(Crystal::DWARF::DW_FORM_data16).should eq(UInt64::MAX)

      data16_overflow = IO::Memory.new
      data16_overflow.write_bytes(UInt64::MAX.to_u128 + 1_u128, IO::ByteFormat::SystemEndian)
      data16_overflow_info = Crystal::DWARF::Info.new(false, sizeof(LibC::SizeT).to_u8, 0_u64, data16_overflow.to_slice, 4_u16, 0_u8, 0_u64, 0_u64, 0_u64)
      expect_raises(OverflowError, "Arithmetic overflow") do
        data16_overflow_info.read_uint64_attribute(Crystal::DWARF::DW_FORM_data16)
      end
    end

    it "rejects malformed inputs independently across scalar readers and resolve_form" do
      # Unknown form
      unknown_info = Crystal::DWARF::Info.new(false, 8_u8, 0_u64, Bytes.empty, 4_u16, 0_u8, 0_u64, 0_u64, 0_u64)
      expect_raises(Crystal::DWARF::Error, "Unknown FORM value=65535") do
        unknown_info.read_uint64_attribute(0xffff_u32)
      end

      # Truncated 4-byte and 8-byte addresses
      addr4_info = Crystal::DWARF::Info.new(false, 4_u8, 0_u64, Bytes[0x01, 0x02, 0x03], 4_u16, 0_u8, 0_u64, 0_u64, 0_u64)
      expect_raises(IO::EOFError, "End of file reached") { addr4_info.read_addr_attribute }

      addr8_info = Crystal::DWARF::Info.new(false, 8_u8, 0_u64, Bytes[0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07], 4_u16, 0_u8, 0_u64, 0_u64, 0_u64)
      expect_raises(IO::EOFError, "End of file reached") { addr8_info.read_addr_attribute }

      # Truncated 32-bit and 64-bit section offsets
      off32_info = Crystal::DWARF::Info.new(false, 8_u8, 0_u64, Bytes[0x01, 0x02, 0x03], 4_u16, 0_u8, 0_u64, 0_u64, 0_u64)
      expect_raises(IO::EOFError, "End of file reached") { off32_info.read_section_offset }

      off64_info = Crystal::DWARF::Info.new(true, 8_u8, 0_u64, Bytes[0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07], 4_u16, 0_u8, 0_u64, 0_u64, 0_u64)
      expect_raises(IO::EOFError, "End of file reached") { off64_info.read_section_offset }

      # Unterminated inline string
      str_info = Crystal::DWARF::Info.new(false, 8_u8, 0_u64, Bytes[0x41, 0x42], 4_u16, 0_u8, 0_u64, 0_u64, 0_u64)
      expect_raises(IO::EOFError, "End of file reached") { str_info.read_string_bytes }

      # Truncated DW_FORM_indirect in resolve_form
      ind_empty = Crystal::DWARF::Info.new(false, 8_u8, 0_u64, Bytes.empty, 4_u16, 0_u8, 0_u64, 0_u64, 0_u64)
      expect_raises(IO::EOFError, "End of file reached") { ind_empty.resolve_form(Crystal::DWARF::DW_FORM_indirect) }

      ind_trunc = Crystal::DWARF::Info.new(false, 8_u8, 0_u64, Bytes[0x80], 4_u16, 0_u8, 0_u64, 0_u64, 0_u64)
      expect_raises(IO::EOFError, "End of file reached") { ind_trunc.resolve_form(Crystal::DWARF::DW_FORM_indirect) }

      # Direct vs indirect DW_FORM_implicit_const in skip_attribute_value
      direct_info = Crystal::DWARF::Info.new(false, 8_u8, 0_u64, Bytes[0x80], 4_u16, 0_u8, 0_u64, 0_u64, 0_u64)
      direct_info.skip_attribute_value(Crystal::DWARF::DW_FORM_implicit_const) # consumes 0 bytes

      indirect_info = Crystal::DWARF::Info.new(false, 8_u8, 0_u64, Bytes[0x80], 4_u16, 0_u8, 0_u64, 0_u64, 0_u64)
      expect_raises(IO::EOFError, "End of file reached") do
        indirect_info.skip_attribute_value(Crystal::DWARF::DW_FORM_implicit_const, indirect: true)
      end
    end
  end

  describe "Crystal::DWARF::Info#read_attribute_value" do
    it "reads direct and indirect DW_FORM_implicit_const values as Int64 and preserves stream alignment" do
      stream = IO::Memory.new
      # Indirect implicit_const = Int32::MAX + 1 (2_147_483_648)
      write_uleb128(stream, Crystal::DWARF::DW_FORM_implicit_const)
      stream.write(Bytes[0x80, 0x80, 0x80, 0x80, 0x08])
      # Indirect implicit_const = Int64::MAX
      write_uleb128(stream, Crystal::DWARF::DW_FORM_implicit_const)
      stream.write(Bytes[0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x00])
      # Indirect implicit_const = Int64::MIN
      write_uleb128(stream, Crystal::DWARF::DW_FORM_implicit_const)
      stream.write(Bytes[0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x7f])
      # Following attribute to verify exact cursor alignment
      stream.write_byte(0xab_u8)

      info = Crystal::DWARF::Info.new(false, 8_u8, 0_u64, stream.to_slice, 5_u16, 0_u8, 0_u64, 0_u64, 0_u64)
      # Direct DW_FORM_implicit_const returns implicit_const_value without advancing reader
      info.read_attribute_value(Crystal::DWARF::DW_FORM_implicit_const, -7).should eq(-7)
      info.read_attribute_value(Crystal::DWARF::DW_FORM_indirect, 0).should eq(Int32::MAX.to_i64 + 1_i64)
      info.read_attribute_value(Crystal::DWARF::DW_FORM_indirect, 0).should eq(Int64::MAX)
      info.read_attribute_value(Crystal::DWARF::DW_FORM_indirect, 0).should eq(Int64::MIN)
      info.read_attribute_value(Crystal::DWARF::DW_FORM_data1, 0).should eq(0xab_u8)

      # Overflow: 11-byte overlong SLEB128 (one byte too long)
      overlong = IO::Memory.new
      write_uleb128(overlong, Crystal::DWARF::DW_FORM_implicit_const)
      overlong.write(Bytes[0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x00])
      overlong_info = Crystal::DWARF::Info.new(false, 8_u8, 0_u64, overlong.to_slice, 5_u16, 0_u8, 0_u64, 0_u64, 0_u64)
      expect_raises(OverflowError, "SLEB128 value overflows Int64") do
        overlong_info.read_attribute_value(Crystal::DWARF::DW_FORM_indirect, 0)
      end

      # Truncated payload
      trunc = IO::Memory.new
      write_uleb128(trunc, Crystal::DWARF::DW_FORM_implicit_const)
      trunc.write_byte(0x80_u8)
      trunc_info = Crystal::DWARF::Info.new(false, 8_u8, 0_u64, trunc.to_slice, 5_u16, 0_u8, 0_u64, 0_u64, 0_u64)
      expect_raises(IO::EOFError, "End of file reached") do
        trunc_info.read_attribute_value(Crystal::DWARF::DW_FORM_indirect, 0)
      end
    end
  end
end
