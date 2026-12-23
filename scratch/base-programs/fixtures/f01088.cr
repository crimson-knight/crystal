struct Int32
  def foo
    1
  end
end

struct Char
  def foo
    1
  end
end

a = 1 || "" || 'a'
if a.is_a?(Int32) || a.is_a?(Char)
  a.foo
else
  1
end
