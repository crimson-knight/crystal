def foo
  yield
  ""
end

a = foo do
  break if false
  break ""
end

a.nil?
