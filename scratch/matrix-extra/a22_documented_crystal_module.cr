# Tools.
module Crystal
  # A tool. Uses `Bounds` and `Crystal::Bounds`.
  class Tool
    # Reads `Bounds`.
    def read
      1
    end
  end
end
# Mine.
struct Bounds
end
puts Crystal::Tool.new.read
