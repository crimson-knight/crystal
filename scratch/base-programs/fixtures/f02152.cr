class Foo
  class Bar
    class Baz
    end
  end

  @x : Bar::Baz

  def initialize(value : ::Foo::Bar::Baz)
    @x = value
  end
end
