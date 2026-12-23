require "json"
annotation Mark
end

macro mark_it(name)
  @[NoSuchName]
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
