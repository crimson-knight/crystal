class Foo
end

class Bar < Foo
end

f = Foo.new || Bar.new
if f
  1
else
  2
end
