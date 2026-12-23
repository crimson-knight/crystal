def foo
  yield 'a'
end

a = foo do |a|
  1
end
