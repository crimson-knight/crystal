class Foo
end

class Bar < Foo
  def foo
    2
  end
end

f = Bar.new || Foo.new
if f.is_a?(Bar)
  f.foo
else
  1
end
