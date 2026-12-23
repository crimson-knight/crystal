struct Int
  def foo(i)
    yield self, i
  end
end

3.foo(2) do |x, i|
  x &+ i
end
