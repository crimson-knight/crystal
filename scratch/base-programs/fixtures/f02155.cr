class Foo
  private class Bar
  end
  private class Baz
    @x : Bar
    def initialize(value)
      @x = value
    end
  end
end
