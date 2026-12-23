class Foo
  def bar
    1
  end
end

while (foo = Foo.new || nil)
  foo.bar
end
1
