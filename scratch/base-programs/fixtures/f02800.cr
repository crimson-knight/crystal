struct Int
  def foo
    yield self
  end
end

3.foo do |x|
  x &+ 1
end
