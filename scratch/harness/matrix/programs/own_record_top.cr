# Mine.
record Bounds do
  def low
    1
  end
end

# Reads `Bounds`.
def low(b : Bounds)
  b.low
end
puts low(Bounds.new)
