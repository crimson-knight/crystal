class Foo
  private class Bar
    class Baz
    end
  end

  @x : Bar:: Baz

  def initialize(value)
    @x = value
  end
end
