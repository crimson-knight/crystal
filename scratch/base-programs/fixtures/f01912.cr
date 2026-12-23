class Foo
  def bar
    1
  end
end

foo = Foo.new || nil
while foo
  foo.bar
end
1
