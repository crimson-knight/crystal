macro bar
  module Bar
  end
end

class Foo
  private bar
end

Foo::Bar
