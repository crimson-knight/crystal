def foo
  yield
  ""
end

a = foo do
  break
end

a.nil?
