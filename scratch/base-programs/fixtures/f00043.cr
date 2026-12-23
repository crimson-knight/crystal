  abstract class Foo
    abstract def foo : Int32
  end

  class Bar < Foo
    def foo : Unknown
    end
  end
