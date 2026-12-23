struct Enum
  def includes?(other : self)
    (value & other.value) != 0
  end
end

@[Flags]
enum Day
  SomeMonday
  SomeTuesday
  SomeWednesday
end

day = Day.new(3)
day.some_wednesday?
