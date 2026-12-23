struct Char
  def &+(other : Int32)
    other
  end
end

struct Bool
  def foo
    2
  end
end

a = 1 || 'a' || false
if a.is_a?(Int32 | Char)
  a &+ 2
else
  a.foo
end
