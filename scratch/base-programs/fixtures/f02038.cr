def foo
  yield
end

f = -> { 1 }
foo &f
