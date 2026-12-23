module Crystal::Mica::BoundaryProbe
  @@counter = 0
  TABLE = [1, 2, 3]
  @[ThreadLocal]
  @@thread_counter = 5

  def self.bump
    @@counter += 1
  end

  def self.counter
    @@counter
  end

  def self.grow_table
    TABLE << TABLE.size + 1
  end

  def self.table_id
    TABLE.object_id
  end

  def self.literal
    "island-literal"
  end

  @[NoInline]
  def self.raise_above_two(number)
    raise ArgumentError.new("too big: #{number}") if number > 2
    number
  end

  def self.next_thread_counter
    @@thread_counter += 1
  end

  def self.call_back(&block : -> Int32)
    block.call
  end

  def self.hit_program_side
    ProgramSide.hit
  end
end

class ProgramSide
  @@hits = 0

  def self.hit
    @@hits += 1
  end

  def self.hits
    @@hits
  end
end

3.times { Crystal::Mica::BoundaryProbe.bump }
puts Crystal::Mica::BoundaryProbe.counter
Crystal::Mica::BoundaryProbe.grow_table
puts Crystal::Mica::BoundaryProbe::TABLE.inspect
puts Crystal::Mica::BoundaryProbe::TABLE.object_id == Crystal::Mica::BoundaryProbe.table_id
puts Crystal::Mica::BoundaryProbe.literal.object_id == "island-literal".object_id
puts Crystal::Mica::BoundaryProbe.next_thread_counter, Crystal::Mica::BoundaryProbe.next_thread_counter
Crystal::Mica::BoundaryProbe.hit_program_side
ProgramSide.hit
puts ProgramSide.hits
puts Crystal::Mica::BoundaryProbe.call_back { ProgramSide.hits * 10 }
begin
  Crystal::Mica::BoundaryProbe.raise_above_two(3)
rescue error
  puts error.message
  puts error.backtrace.any?(&.includes?("raise_above_two"))
end
begin
  Regex.new("(unclosed")
rescue error
  puts error.class
end
begin
  YAML.parse("a: [1, 2")
rescue error
  puts error.class
end
