class Foo
  def [](index)
    index &+ 1
  end
end

a, b, c = Foo.new
a &* 100 &+ b &* 10 &+ c
