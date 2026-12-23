def baz(x)
  1
end

struct Nil
  def bar
    baz(self)
  end
end

def foo
  1
  nil
end

foo.bar
