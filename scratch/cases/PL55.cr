struct Bounds
  def low
    1
  end
end
module Crystal
  module Tool
    def self.low
      Bounds.new.low
    end
  end
end
p Crystal::Tool.low
