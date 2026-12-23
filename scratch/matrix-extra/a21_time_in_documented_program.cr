# Adds to time.
struct Time
  # Doubles.
  def self.double(year : Int32) : Int32
    days_in_year(year) * 2
  end
  # Own guard. See `Time.leap_year?` and `Crystal::MethodBounds`.
  def self.leap_year?(year : String) : Bool
    leap_year?(year.to_i)
  end
end
puts Time.double(2000)
puts Time.leap_year?("2000")
begin
  Time.days_in_month(10_000, 2)
rescue ex : ArgumentError
  puts ex.message
end
begin
  Time.days_in_month(2000, 13)
rescue ex : ArgumentError
  puts ex.message
end
puts Time.days_in_month(2000_i64, 2_u8)
