macro bar
  baz
end

macro baz
  class Bar
  end
end

class Foo
  private bar
end

Foo::Bar
