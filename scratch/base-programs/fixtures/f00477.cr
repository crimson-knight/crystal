class Foo
  class Bar(T)
    def initialize(x : T)
      @x = x
    end
  end
end

Foo::Bar.new(1)
