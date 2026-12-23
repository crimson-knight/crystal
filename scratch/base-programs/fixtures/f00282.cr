def foo
  yield true
end

a = 1
foo do |a|
  a
end
a
