class Bounds
  def size
    3
  end
end
class Crystal::Frame < Bounds
end
module Crystal
  class Panel < Bounds
  end
end
puts Crystal::Frame.new.size
puts Crystal::Panel.new.size
