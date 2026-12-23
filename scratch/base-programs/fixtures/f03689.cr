def lala
  1
end

class Foo
  macro method_missing(call)
    2
  end

  def bar
    lala
  end
end

foo = Foo.new
foo.bar
