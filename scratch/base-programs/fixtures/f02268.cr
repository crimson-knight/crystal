class Foo
  class Baz
    def foo
      1
    end
  end

  def x : Baz
    Baz.new
  end
end

class Bar < Foo
  class Baz
  end
end

Bar.new.x.foo
