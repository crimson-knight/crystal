macro bar
  class Bar
  end
end

class Foo
  private bar
end

Foo::Bar
