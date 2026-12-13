# The frontend exposes diagnostics as values. No packed Location leaves the
# check, so its file and overflow indexes can live exactly as long as the
# retained program. Keep the active table local to the checking fiber.
class Crystal::FrontendLocationTable
  # Match Location's reserved zero and NO_FILENAME indexes.
  @list_of_files = [nil, nil] of String | VirtualFile | Nil
  @index_by_filename = {} of String => UInt32
  @list_of_overflows = [] of {UInt32, Int32, Int32}
  @last_filename : String?
  @last_index = 0_u32

  # Returns the same index for repeated uses of a source path.
  def file_index(filename : String) : UInt32
    return @last_index if filename.same?(@last_filename)
    @last_filename = filename
    @last_index = @index_by_filename[filename] ||= append_file(filename)
  end

  # Registers a new source path or macro expansion.
  def append_file(file : String | VirtualFile) : UInt32
    index = @list_of_files.size.to_u32
    @list_of_files << file
    index
  end

  # Resolves a packed index to its original source or macro expansion.
  def filename_at(index : UInt32) : String | VirtualFile | Nil
    @list_of_files[index]?
  end

  protected def overflow_count : UInt32
    @list_of_overflows.size.to_u32
  end

  # Records coordinates that exceed the inline bit fields. The last slot
  # in an Int32-sized array is Int32::MAX - 1.
  def add_overflow(file_index : UInt32, line_number : Int32, column_number : Int32) : UInt32
    index = overflow_count
    raise IndexError.new("frontend location overflow table is full") if index >= Int32::MAX

    @list_of_overflows << {file_index, line_number, column_number}
    index
  end

  # Recovers coordinates from the overflow table.
  def overflow_at(index : UInt32) : {UInt32, Int32, Int32}
    @list_of_overflows[index]
  end

  # Each array has at most Int32::MAX elements. The sum fits in UInt32.
  def entry_count : UInt32
    @list_of_files.size.to_u32 + @list_of_overflows.size.to_u32
  end
end

class Fiber
  # :nodoc:
  property frontend_location_table : Crystal::FrontendLocationTable?
end
