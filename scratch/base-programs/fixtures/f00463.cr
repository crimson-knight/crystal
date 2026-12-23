class Foo
end

class Bar(T) < Foo
end

x = Foo.new.as(Foo)
if x.is_a?(Bar)
  x.as(Bar)
end
