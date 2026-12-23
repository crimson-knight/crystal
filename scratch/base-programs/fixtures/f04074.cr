struct Char
  def to_i!
    10
  end
end

def foo
  yield
end

a = 1
foo do
  a = 'a'
end
a.to_i!
