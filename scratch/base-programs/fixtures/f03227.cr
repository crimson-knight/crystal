class Foo
  @next : Foo | Bar | Nil

  def next=(n)
    @next = n
  end

  def next
    @next
  end
end

class Bar
  @next : Foo | Bar | Nil

  def next=(n)
    @next = n
  end

  def next
    @next
  end
end

def foo(x, y)
  if n = x.next
    n.next = y
  end
end

a = Foo.allocate
a.next = Bar.allocate

foo(a, Bar.allocate)

c = Foo.allocate
c.next = Bar.allocate

foo(c, c.next)
