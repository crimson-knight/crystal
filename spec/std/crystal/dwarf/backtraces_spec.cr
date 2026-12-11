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
  end
end
