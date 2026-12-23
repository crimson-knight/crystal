class Foo
end

class Bar
end

a = Foo.new || Bar.new || nil
if a.is_a?(Foo)
  b = a
  1
else
  2
end
