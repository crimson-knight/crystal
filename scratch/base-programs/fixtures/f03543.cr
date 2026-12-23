class Foo
  macro foo
    1 &+ 2
  end

  def bar
    foo
  end
end

Foo.new.bar
