macro lala(exp)
  {{exp}}
end

def foo
  bar do
    return 123
  end
end

def bar
  return yield
end

lala foo
