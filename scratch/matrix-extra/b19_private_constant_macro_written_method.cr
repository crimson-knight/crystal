private LIMIT = 5
private class Problem < Exception
end
macro make(name)
  @[Bounds(x: {1..LIMIT, Problem, "got %{value}, 100%%"})]
  def {{ name.id }}(x : Int32)
    raise Problem.new unless x <= LIMIT
    x
  end
end
make read
class Row
  make read
end
puts read(1)
puts Row.new.read(2)
