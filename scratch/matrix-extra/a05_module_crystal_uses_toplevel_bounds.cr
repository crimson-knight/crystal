class Bounds
  def size
    3
  end
end
module Crystal
  module MyTool
    def self.size
      Bounds.new.size
    end
  end
end
puts Crystal::MyTool.size
