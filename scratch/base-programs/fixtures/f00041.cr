  abstract class Foo(T)
    abstract def foo : T
  end

  class Bar < Foo(Int32)
    def foo
    end
  end
