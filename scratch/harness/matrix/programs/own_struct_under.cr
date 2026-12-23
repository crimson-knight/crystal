module Crystal
  # Mine.
  struct Bounds
    def low
      1
    end
  end

  # Reads `Bounds`.
  class Tool
  end
end
puts Crystal::Bounds.new.low
