class Foo
  def x
    1
  end
end

class Bar < Foo
  def x
    2
  end
end

f = ->(foo : Foo) { foo.x }
f.call Bar.new
