class Foo
  private class Bar
  end
  private class Baz
    @x : Bar
    def initialize(value : Bar)
      @x = value
    end
  end
end
