def once
  yield
end

def foo
  return 1
ensure
  once do
    return 2
  end
end

foo
