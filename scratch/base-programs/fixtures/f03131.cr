def foo
  yield
end

a = 1
->{ ->{ foo { a } } }.call.call
