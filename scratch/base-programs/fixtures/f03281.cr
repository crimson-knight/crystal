struct Enum
  def ==(other : self)
    value == other.value
  end
end

enum Day
  SomeMonday
  SomeTuesday
end

day = Day::SomeTuesday
day.some_tuesday?
