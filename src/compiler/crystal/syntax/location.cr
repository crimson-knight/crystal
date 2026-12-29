require "weak_ref"

# The location source can also be required on its own, before the parser.
class Crystal::VirtualFile
end

# The compiler and syntax clients share this one implementation. AST nodes
# store only the word in either case. A frontend can select its own tables
# on the checking fiber, so read the word in the owning program's scope.
private macro define_syntax_location
  include Comparable(self)

  {% if @type.class? %}
    # Source extensions can read these three fields directly.
    @filename : String | VirtualFile | Nil
    @line_number : Int32 = 0
    @column_number : Int32 = 0
  {% end %}

  # Bits of the word, from the top: one bit that marks an index into the
  # overflow table, then the file index, the line number and the column number.
  private FILE_BITS   = 25
  private LINE_BITS   = 22
  private COLUMN_BITS = 16
  private OVERFLOW    = 1_u64 << 63

  # File index of a location without a filename. Index 0 is never used, so
  # the word of a location is never zero and zero can stand for "no location".
  private NO_FILENAME = 1_u32

  @@files = [nil, nil] of String | WeakRef(VirtualFile) | Nil
  @@file_indexes = {} of String => UInt32
  @@last_filename : String?
  @@last_file_index = 0_u32
  @@overflow = [] of {UInt32, Int32, Int32}
  # Line shifts of files a build server edited in place (see `.shift_lines`),
  # by file index, and the first index of each file that has more than one.
  @@line_shift_by_file_index = {} of UInt32 => LineShift
  @@first_index_by_file_index = {} of UInt32 => UInt32
  @@has_line_shifts = false
  # Syntax clients can use multiple workers on a default build. The last
  # filename and its index must change together with the tables they name.
  @@mutex = Thread::Mutex.new

  # The word that represents this location (see `.from_bits?`).
  getter bits : UInt64

  def initialize(filename : String | VirtualFile | Nil, line_number : Int32, column_number : Int32)
    {% if @type.class? %}
      @filename = filename
      @line_number = line_number
      @column_number = column_number
    {% end %}
    file_index = \{% if Crystal.has_constant?("FrontendLocationTable") %}
                   table = Fiber.current.frontend_location_table
                   table && filename.is_a?(String) ? table.file_index(filename) : Location.file_index(filename)
                 \{% else %}
                   Location.file_index(filename)
                 \{% end %}
    if file_index < (1_u32 << FILE_BITS) && 0 <= line_number < (1 << LINE_BITS) && 0 <= column_number < (1 << COLUMN_BITS)
      @bits = (file_index.to_u64 << (LINE_BITS + COLUMN_BITS)) | (line_number.to_u64 << COLUMN_BITS) | column_number.to_u64
    else
      @bits = OVERFLOW | Location.add_overflow(file_index, line_number, column_number)
    end
  end

  protected def initialize(@bits : UInt64)
    {% if @type.class? %}
      @filename = filename
      @line_number = line_number
      @column_number = column_number
    {% end %}
  end

  # Returns the location that *bits* represents, or `nil` when *bits* is zero.
  def self.from_bits?(bits : UInt64) : Location?
    bits == 0 ? nil : new(bits)
  end

  # Returns the word of *location*, or zero for `nil`.
  def self.bits(location : Location?) : UInt64
    location ? location.bits : 0_u64
  end

  def filename : String | VirtualFile | Nil
    index = unpack[0]
    \{% if Crystal.has_constant?("FrontendLocationTable") %}
      if table = Fiber.current.frontend_location_table
        return table.filename_at(index)
      end
    \{% end %}
    Location.filename_at(index)
  end

  def line_number : Int32
    unpack[1]
  end

  def column_number : Int32
    unpack[2]
  end

  protected def unpack : {UInt32, Int32, Int32}
    bits = @bits
    unpacked =
      if bits & OVERFLOW != 0
        Location.overflow_at((bits & ~OVERFLOW).to_i32!)
      else
        {
          (bits >> (LINE_BITS + COLUMN_BITS)).to_u32!,
          ((bits >> COLUMN_BITS) & ((1_u64 << LINE_BITS) - 1)).to_i32!,
          (bits & ((1_u64 << COLUMN_BITS) - 1)).to_i32!,
        }
      end
    return unpacked unless @@has_line_shifts
    \{% if Crystal.has_constant?("FrontendLocationTable") %}
      # A process file version can have the same index as a frontend file.
      return unpacked if Fiber.current.frontend_location_table
    \{% end %}
    Location.shifted(unpacked)
  end

  # *unpacked* with its line moved by the shifts of its file version, and
  # its file index replaced by the file's first index, so that two words for
  # one place in two versions of a file unpack the same.
  protected def self.shifted(unpacked : {UInt32, Int32, Int32}) : {UInt32, Int32, Int32}
    file_index, line_number, column_number = unpacked
    if shift = @@line_shift_by_file_index[file_index]?
      line_number = shift.apply(line_number)
    end
    {@@first_index_by_file_index[file_index]? || file_index, line_number, column_number}
  end

  # Starts a new version of *filename*: locations made from now on get a new
  # file index, so that a later `.shift_lines` leaves them alone. Returns the
  # indexes of the earlier versions. A build server calls this before it
  # parses the new text of a file it edits in place.
  def self.start_new_version(filename : String) : Array(UInt32)
    synchronize do
      earlier = @@file_indexes[filename]?
      return [] of UInt32 unless earlier
      first = @@first_index_by_file_index[earlier]? || earlier
      list_of_indexes = [first]
      @@first_index_by_file_index.each { |index, its_first| list_of_indexes << index if its_first == first }
      @@files << filename
      index = (@@files.size - 1).to_u32
      @@file_indexes[filename] = index
      @@first_index_by_file_index[index] = first
      @@last_filename = nil
      @@has_line_shifts = true
      list_of_indexes
    end
  end

  # Moves the line of every location in the file versions *list_of_indexes*
  # (from `.start_new_version`) by *shift*, after any earlier shift: for a
  # build server that keeps nodes parsed from an earlier text of a file it
  # edited. Each node keeps its word; the line moves when it is read.
  def self.shift_lines(list_of_indexes : Array(UInt32), shift : LineShift) : Nil
    synchronize do
      list_of_indexes.each do |index|
        earlier = @@line_shift_by_file_index[index]?
        @@line_shift_by_file_index[index] = earlier ? earlier.then(shift) : shift
      end
      @@has_line_shifts = true
    end
  end

  # A map from the line numbers of one text of a file to those of a later
  # text: steps of {first line, offset}, sorted by line, where a line moves by
  # the offset of the last step at or before it. Lines before the first step
  # stay where they are.
  struct LineShift
    getter list_of_steps : Array({Int32, Int32})

    def initialize(list_of_steps : Array({Int32, Int32}))
      @list_of_steps = LineShift.merged(list_of_steps)
    end

    def apply(line_number : Int32) : Int32
      line_number + offset_at(line_number)
    end

    def offset_at(line_number : Int32) : Int32
      index = @list_of_steps.bsearch_index { |(first_line, _)| first_line > line_number } || @list_of_steps.size
      index == 0 ? 0 : @list_of_steps[index - 1][1]
    end

    # Whether no line moves.
    def identity? : Bool
      @list_of_steps.all? { |(_, offset)| offset == 0 }
    end

    # This shift followed by *other*.
    def then(other : LineShift) : LineShift
      first_step = @list_of_steps.first? || return other
      list_of_steps = [] of {Int32, Int32}
      # Lines before this shift's first step stay, so only *other* moves them.
      other.list_of_steps.each do |(other_first, other_offset)|
        list_of_steps << {other_first, other_offset} if other_first < first_step[0]
      end
      @list_of_steps.each_with_index do |(first_line, offset), index|
        last_line = @list_of_steps[index + 1]?.try { |(next_first, _)| next_first - 1 }
        list_of_steps << {first_line, offset + other.offset_at(first_line + offset)}
        other.list_of_steps.each do |(other_first, other_offset)|
          step_line = other_first - offset
          next unless first_line < step_line
          next if last_line && step_line > last_line
          list_of_steps << {step_line, offset + other_offset}
        end
      end
      LineShift.new(list_of_steps)
    end

    protected def self.merged(list_of_steps : Array({Int32, Int32})) : Array({Int32, Int32})
      result = [] of {Int32, Int32}
      list_of_steps.sort_by(&.[0]).each do |step|
        last = result.last?
        if last && last[0] == step[0]
          result[-1] = step
        elsif last.nil? || last[1] != step[1]
          result << step
        end
      end
      result
    end
  end

  private def self.synchronize(&)
    @@mutex.synchronize { yield }
  end

  # The filename table, the overflow table and the line shifts, which give
  # location words their meaning. A snapshot of a typed program
  # (`InferPersist`) stores them, and the process that loads it restores
  # them before it reads a location, so the words in its nodes keep their
  # meaning. A virtual file the table no longer held is `nil`.
  record Tables,
    list_of_files : Array(String | VirtualFile | Nil),
    file_indexes : Hash(String, UInt32),
    list_of_overflows : Array({UInt32, Int32, Int32}),
    line_shift_by_file_index : Hash(UInt32, LineShift),
    first_index_by_file_index : Hash(UInt32, UInt32),
    has_line_shifts : Bool

  def self.tables : Tables
    synchronize do
      list_of_files = @@files.map do |file|
        file.is_a?(WeakRef(VirtualFile)) ? file.value : file
      end
      Tables.new(list_of_files, @@file_indexes.dup, @@overflow.dup, @@line_shift_by_file_index.dup,
        @@first_index_by_file_index.dup, @@has_line_shifts)
    end
  end

  # Replaces the tables with *tables*. Only a process that has made no
  # location of its own yet may do this.
  def self.restore(tables : Tables) : Nil
    synchronize do
      @@files = tables.list_of_files.map do |file|
        file.is_a?(VirtualFile) ? WeakRef.new(file) : file
      end
      @@file_indexes = tables.file_indexes
      @@overflow = tables.list_of_overflows
      @@line_shift_by_file_index = tables.line_shift_by_file_index
      @@first_index_by_file_index = tables.first_index_by_file_index
      @@has_line_shifts = tables.has_line_shifts
      @@last_filename = nil
      @@last_file_index = 0_u32
    end
  end

  # Whether a location was made in this process.
  def self.any_made? : Bool
    synchronize { @@files.size > 2 || !@@overflow.empty? }
  end

  # Registers *file* in the filename table and returns its index. The table
  # in an active frontend owns the file. The process table holds it weakly,
  # so whoever creates a `VirtualFile` keeps it alive for
  # as long as its locations are in use (the program does, for the files of
  # its macro expansions).
  def self.register(file : VirtualFile) : UInt32
    \{% if Crystal.has_constant?("FrontendLocationTable") %}
      if table = Fiber.current.frontend_location_table
        return table.append_file(file)
      end
    \{% end %}
    synchronize do
      @@files << WeakRef.new(file)
      (@@files.size - 1).to_u32
    end
  end

  # Replaces entries whose `VirtualFile` has already been collected with `nil`
  # and returns how many dead `WeakRef` shells were dropped. Although the
  # target files are already gone, thousands of dead `WeakRef` shells left
  # scattered across the heap pin their Boehm GC pages and prevent the
  # collector from coalescing and unmapping freed front-end memory.
  def self.prune_dead_virtual_files : Int32
    pruned = 0
    synchronize do
      @@files.each_with_index do |file, index|
        if file.is_a?(WeakRef(VirtualFile)) && file.value.nil?
          @@files[index] = nil
          pruned += 1
        end
      end
    end
    pruned
  end

  protected def self.file_index(filename : VirtualFile) : UInt32
    filename.file_index
  end

  protected def self.file_index(filename : Nil) : UInt32
    NO_FILENAME
  end

  protected def self.file_index(filename : String) : UInt32
    synchronize do
      # The lexer asks for the same filename object once per token.
      if filename.same?(@@last_filename)
        @@last_file_index
      else
        index = @@file_indexes[filename]?
        unless index
          @@files << filename
          index = @@file_indexes[filename] = (@@files.size - 1).to_u32
        end
        @@last_filename = filename
        @@last_file_index = index
      end
    end
  end

  protected def self.filename_at(index : UInt32) : String | VirtualFile | Nil
    file = synchronize { @@files[index]? }
    file.is_a?(WeakRef(VirtualFile)) ? file.value : file
  end

  protected def self.add_overflow(file_index : UInt32, line_number : Int32, column_number : Int32) : UInt64
    \{% if Crystal.has_constant?("FrontendLocationTable") %}
      if table = Fiber.current.frontend_location_table
        return table.add_overflow(file_index, line_number, column_number).to_u64
      end
    \{% end %}
    synchronize do
      @@overflow << {file_index, line_number, column_number}
      (@@overflow.size - 1).to_u64
    end
  end

  protected def self.overflow_at(index : Int32) : {UInt32, Int32, Int32}
    \{% if Crystal.has_constant?("FrontendLocationTable") %}
      if table = Fiber.current.frontend_location_table
        return table.overflow_at(index.to_u32)
      end
    \{% end %}
    synchronize { @@overflow[index] }
  end

  def ==(other : Location) : Bool
    return true if @bits == other.bits
    # Two words can only stand for the same location when one of them is in
    # the overflow table.
    return false if (@bits | other.bits) & OVERFLOW == 0 && !@@has_line_shifts
    unpack == other.unpack
  end

  def hash(hasher)
    unpack.hash(hasher)
  end

  # Returns a location from a string representation. Used by compiler tools like
  # `context` and `implementations`.
  def self.parse(cursor : String, *, expand : Bool = false) : self
    file_and_line, _, col = cursor.rpartition(':')
    file, _, line = file_and_line.rpartition(':')

    raise ArgumentError.new "cursor location must be file:line:column" if file.empty? || line.empty? || col.empty?

    file = File.expand_path(file) if expand

    line_number = line.to_i? || 0
    if line_number <= 0
      raise ArgumentError.new "line must be a positive integer, not #{line}"
    end

    column_number = col.to_i? || 0
    if column_number <= 0
      raise ArgumentError.new "column must be a positive integer, not #{col}"
    end

    new(file, line_number, column_number)
  end

  # Returns the directory name of this location's filename. If
  # the filename is a VirtualFile, this is invoked on its expanded
  # location.
  def dirname : String?
    original_filename.try { |filename| File.dirname(filename) }
  end

  # Returns the Location whose filename is a String, not a VirtualFile,
  # traversing virtual file expanded locations.
  def expanded_location
    case filename = self.filename
    when String
      self
    when VirtualFile
      filename.expanded_location.try &.expanded_location
    else
      nil
    end
  end

  # Returns the Location whose filename is a String, not a VirtualFile,
  # traversing virtual file expanded locations leading to the original user source code
  def macro_location
    case filename = self.filename
    when String
      self
    when VirtualFile
      filename.macro.location.try(&.macro_location)
    else
      nil
    end
  end

  # Returns the filename of the `expanded_location`
  def original_filename
    expanded_location.try &.filename.as?(String)
  end

  def between?(min, max)
    return false unless min && max

    min <= self && self <= max
  end

  def inspect(io : IO) : Nil
    to_s(io)
  end

  def to_s(io : IO) : Nil
    io << filename << ':' << line_number << ':' << column_number
  end

  def pretty_print(pp)
    pp.text to_s
  end

  def <=>(other)
    self_file = self.filename
    other_file = other.filename
    if self_file.is_a?(String) && other_file.is_a?(String) && self_file == other_file
      {line_number, column_number} <=> {other.line_number, other.column_number}
    else
      nil
    end
  end

  def equals?(other)
    return false unless (self.filename || "") == (other.filename || "")
    return false unless line_number == other.line_number
    return false unless column_number == other.column_number
    true
  end

  # Returns the number of lines between start and finish locations.
  def self.lines(start, finish)
    return unless start && finish && start.filename == finish.filename
    start, finish = finish, start if finish < start

    finish.line_number - start.line_number + 1
  end
end

{% if flag?(:syntax_location_class) %}
  # A source location extended as a class by a syntax tool.
  class Crystal::Location
    define_syntax_location
  end
{% else %}
  # :nodoc:
  # Marks this declaration for the compiler even if a class came first.
  Crystal::LOCATION_ACCEPTS_CLASS_EXTENSION = true

  # A source location packed into one 64-bit word.
  struct Crystal::Location
    define_syntax_location
  end
{% end %}
