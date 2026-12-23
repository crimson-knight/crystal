class Foo
end

class Bar
  class Foo
    def foo
      1
    end
  end

  class Baz < Foo
    def self.bar
      Foo.new
    end
  end
end

Bar::Baz.bar.foo
