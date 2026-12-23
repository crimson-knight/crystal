struct Int32
  def foo
    1
  end
end

struct Char
  def bar
    1
  end
end

a = 1 || "" || 'a'
b = a
if a.is_a?(Int32) || b.is_a?(Char)
  a.foo + b.bar
end
