class Moo(T)
  macro moo
    1
  end
end

class Foo < Moo(Int32)
  def foo
    moo
  end
end

Foo.new.foo
