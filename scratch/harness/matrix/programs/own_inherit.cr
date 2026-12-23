# Mine.
class Bounds
  def low
    1
  end
end

class Crystal::Frame < Bounds
end
puts Crystal::Frame.new.low
