struct Nil; end
class Foo; def foo; 1; end; end

if 1 == 1 && (b = Foo.new)
  b.foo
else
  0
end
