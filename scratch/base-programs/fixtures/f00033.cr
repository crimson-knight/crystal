abstract class Foo
  abstract def foo : Int32
end

class Bar < Foo
  struct Int32
  end

  def foo : Int32
    1
  end
end
