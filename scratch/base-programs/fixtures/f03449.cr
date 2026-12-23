class User
  def literal
    Helper.value &+ ARGV.size
  end

  def steps
    sum = 0
    Helper.each_step { |step| sum &+= step }
    sum
  end

  def computed
    Helper.compute(2)
  end

  def limit
    Helper::LIMIT &+ ARGV.size
  end

  def point_y(point : Point)
    point.y
  end

  def area(shape : Shape)
    shape.area
  end
end
