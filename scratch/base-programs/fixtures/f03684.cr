class Foo
  macro method_missing(call)
    1
  end
end

class Bar < Foo
  macro method_missing(call)
    2
  end
end

class Baz < Bar
  macro method_missing(call)
    3
  end
end

foo = Baz.new || Bar.new || Foo.new
foo.lala
