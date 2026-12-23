struct Nil
  def foo
    1
  end
end

class String
  def foo
    2
  end
end

x = 443
if true
  x = nil
else
  x = "a"
end
x.foo
