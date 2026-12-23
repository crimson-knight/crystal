lib LibC
  fun exit : NoReturn
end

class Foo
  def foo
    1
  end
end

foo = Foo.new || nil
LibC.exit unless foo

foo.foo
