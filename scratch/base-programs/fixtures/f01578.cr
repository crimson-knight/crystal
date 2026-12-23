struct Int32
  macro bar
    class Foo
    end
  end
end

def foo
  with 1 yield
end

foo do
  bar do
  end
end
