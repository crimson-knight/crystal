class Foo
  private class Bar
    def self.foo
      1
    end
  end
end

class Foo2 < Foo
  x = Bar.foo
end

x
