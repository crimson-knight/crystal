class Foo
  def bar
    1
  end
end

if foo = (Foo.new || nil)
  foo.bar
else
  10
end
