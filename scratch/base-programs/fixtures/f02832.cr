def foo
  yield
  ""
end

a = foo do
  break nil
end

a.nil?
