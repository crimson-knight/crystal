class Base
end

class Child < Base
end

class Child1 < Child
end

class Gen(T)
  class Entry(T)
    def initialize(@x : T)
    end

    def foo
      1
    end
  end

  def foo(x)
    Entry(T).new(x).foo
  end
end

gen = Gen(Base.class).new
gen.foo(Child || Child1)
