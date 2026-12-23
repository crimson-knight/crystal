struct Nil
  def to_i!
    0
  end
end

def foo
  i = 1
  while i <= 3
    yield i
    i &+= 1
  end
end

a = 0
foo do |x|
  coconio = x if x == 1
  a &+= coconio.to_i!
end
a
