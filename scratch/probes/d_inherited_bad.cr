class Foo
  macro inherited
    @[Bounds(x: 3..2)]
    def a(x : Int32)
    end
  end
end
class Bar < Foo
end
