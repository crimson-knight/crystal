def foo
  yield "hello"
end

a = 1
foo do |a|
  a
end
a
