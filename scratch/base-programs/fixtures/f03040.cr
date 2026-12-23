class Foo
  def foo
    crash.foo
  end
end

def crash
  x = Foo.allocate
  x.foo
  x
end

crash
