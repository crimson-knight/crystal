# crystal: strict

# Owns the source paths, macro expansions and out-of-line coordinates of one
# frontend program. A location is meaningful only while its table is active.
# Decode diagnostics before leaving the scope and discard the table with the
# program to release even the expansions referenced by packed locations.
class Crystal::FrontendLocationTable
  # Match Location's reserved zero and NO_FILENAME indexes.
  @list_of_files = [nil, nil] of String | VirtualFile | Nil
  @index_by_filename = {} of String => UInt32
  @list_of_overflows = [] of {UInt32, Int32, Int32}
  @last_filename : String?
  @last_index = 0_u32

  # Selects this table on the checking fiber and restores its previous table
  # on success or failure. Passes this table to the checking block.
  def with_active(&block : FrontendLocationTable -> Nil) : Nil
    fiber = Fiber.current
    previous = fiber.frontend_location_table
    begin
      fiber.frontend_location_table = self
      block.call(self)
    ensure
      fiber.frontend_location_table = previous
    end
  end

  # Returns the same index for repeated uses of a source path.
  def file_index(filename : String) : UInt32
    return @last_index if filename.same?(@last_filename)
    # Publish the cache key only after a successful append. A refused path
    # must never inherit the previous path's index on a repeated lookup.
    index = @index_by_filename[filename] ||= append_file(filename)
    @last_filename = filename
    @last_index = index
  end

  protected def file_count : UInt32
    @list_of_files.size.to_u32
  end

  # Registers a new source path or macro expansion.
  def append_file(file : String | VirtualFile) : UInt32
    index = file_count
    raise IndexError.new("frontend location file table is full") if index >= Int32::MAX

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
  # Selects the frontend location table, or nil for the process tables.
  property frontend_location_table : Crystal::FrontendLocationTable?
end
