abstract struct Foo
end

struct Bar < Foo
  def foo
    1
  end
end

Bar.new.as(Foo)
