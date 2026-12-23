def foo
  with 1 yield
end

struct Int32
  def bar(x : Int64)
    x
  end
end

foo do
  bar(1)
end
