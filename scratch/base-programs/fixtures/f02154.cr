class Foo
  private class Bar
    class Baz
    end
  end

  @x : Bar::Baz

  def initialize(value : Bar::Baz)
    @x = value
  end
end
