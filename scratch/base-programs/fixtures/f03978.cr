class Counter
  @@count = 0

  @[NoInline]
  def self.bump
    @@count += 1
  end

  def self.count
    @@count
  end
end

LOOKUP = {"alpha" => 1, "beta" => BETA}

def risky(number)
  raise ArgumentError.new("bad #{number}") if number.odd?
  number * 2
end

5.times { Counter.bump }
puts Counter.count, LOOKUP["beta"]
puts (1..4).map { |number| risky(number) rescue "rescued" }.inspect
