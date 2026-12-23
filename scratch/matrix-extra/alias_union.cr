struct Time
  alias Int = Int32 | Int64
end
puts Time.utc(2024, 2, 29).to_s
puts Time.days_in_month(2024, 2), Time.leap_year?(2024), Time.days_in_year(2023)
