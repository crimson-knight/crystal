require "json"

macro mark_it(name)
  @[Mark(1)]
  value = 1
end

private class Row
  def mark_it(name)
    name + 1
  end

  def go
    mark_it(1)
  end
end

puts Row.new.go

annotation Mark
end
