def foo
  yield
end

foo &->{ 123 }
