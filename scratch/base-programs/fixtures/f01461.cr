module Bar
end

class Foo(T)
  include Bar
end

a = Foo(Int32).new || 1
if a.is_a?(Bar)
  a
end
