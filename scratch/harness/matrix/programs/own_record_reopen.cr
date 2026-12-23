# Mine.
record Bounds do
  def low
    1
  end
end

module Crystal
  # Reads `Bounds`.
  class Tool
    # Uses `Bounds#low`.
    def low(b : Bounds)
      b.low
    end
  end
end
puts Crystal::Tool.new.low(Bounds.new)
