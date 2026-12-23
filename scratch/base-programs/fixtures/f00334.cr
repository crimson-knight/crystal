def foo(& : -> _)
  yield
end

def recursive
  if true
    foo { recursive }
  end
end

recursive
