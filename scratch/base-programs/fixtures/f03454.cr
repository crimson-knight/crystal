class Foo
  def foo
    1
  end
end

a = nil
a = Foo.new
if a.is_a?(Foo)
  a.foo
else
  2
end
