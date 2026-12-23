module Units
  enum Int
    Day
    Hour
  end
end
struct Time
  include Units
end
puts Time::Int::Hour
