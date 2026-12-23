def foo
  yield *{1, 2}
end

foo do |x|
  x
end
