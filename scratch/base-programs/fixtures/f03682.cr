class Foo
  def lala
    1
  end

  macro method_missing(call)
    2
  end
end

class Bar < Foo
end

foo = Bar.new || Foo.new
foo.lala
