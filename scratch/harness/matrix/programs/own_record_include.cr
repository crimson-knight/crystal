# Mine.
record Bounds do
  def low
    1
  end
end

module App
  include Crystal

  # Reads `Bounds`.
  def self.low
    Bounds.new.low
  end
end
puts App.low
