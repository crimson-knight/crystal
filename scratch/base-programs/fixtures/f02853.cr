require "prelude"

class Foo(T)
  def initialize(@x : T)
  end

  def each
    yield @x
  end
end

n = 0
f = Foo.new(1) || Foo.new(1.5)
f.each do |x|
  break if x > 2
  n += x
end
n.to_i
