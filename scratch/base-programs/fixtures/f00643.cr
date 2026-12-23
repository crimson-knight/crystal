class Foo
  class Bar
    def self.foo
      Bar.new.foo
    end

    def foo
      1
    end
  end
end

Foo::Bar.foo
