def foo
  yield
end

foo { 1.1 }
foo { 1 }
