def foo
  yield
  true ? return 1 : return 1.1
end

foo {}.to_i!
