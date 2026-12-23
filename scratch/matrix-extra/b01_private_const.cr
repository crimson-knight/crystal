macro mark(name)
  @[Bounds(x: 1..2)]
  def marked(x : Int32)
  end
end
mark(1)
private def mark(name)
  name + 100
end
private LIMIT = mark(1)
p LIMIT
