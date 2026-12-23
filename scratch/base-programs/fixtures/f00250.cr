def foo
  ret = yield
  ret
end

foo { }
