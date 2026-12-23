module Crystal
  # Mine.
  record Bounds do
    def low
      1
    end
  end

  # Reads `Bounds`.
  class Tool
  end
end
puts Crystal::Bounds.new.low
