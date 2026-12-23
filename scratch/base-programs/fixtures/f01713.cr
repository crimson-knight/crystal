abstract class Foo
end

class Bar < Foo
  macro method_missing(call)
    2
  end
end

class Baz < Foo
end

foo = Baz.new || Bar.new
foo.lala
