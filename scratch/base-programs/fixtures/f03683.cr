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

foo = Bar.new || Foo.new
foo.lala
