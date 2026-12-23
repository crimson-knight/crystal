def foo(a)
  yield a
end

foo(3) do |x|
  x &+ 1
end
