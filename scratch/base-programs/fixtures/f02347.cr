class Foo
  def bar(x)
    bar(*{"test"})
  end
end
Foo.new.bar("test")
