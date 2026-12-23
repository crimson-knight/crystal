class Foo
  private class Bar
    def self.foo
      1
    end
  end

  x = Bar.foo
end

x
