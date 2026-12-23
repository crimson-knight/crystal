class Foo
  macro method_added(m)
  end
  @[Bounds(x: 1..2)]
  def a(x : Int32) : Int32
    x
  end
end
Foo.new.a(1)
