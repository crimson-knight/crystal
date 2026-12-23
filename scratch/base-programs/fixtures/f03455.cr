struct Nil
  def foo
    1
  end
end

class Foo
end

a = Foo.new
a = nil
if a.is_a?(Nil)
  a.foo
else
  2
end
