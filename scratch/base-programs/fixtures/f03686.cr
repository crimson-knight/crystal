abstract class Foo
end

class Bar < Foo
  macro method_missing(call)
    2
  end
end

class Baz < Bar
  def lala
    3
  end
end

foo = Baz.new || Bar.new
foo.lala
