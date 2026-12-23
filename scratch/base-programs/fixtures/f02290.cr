class Foo
  def bar(*x)
    1
  end
end

class Foo
  def bar(*x)
    'a'
  end
end

Foo.new.bar 1
