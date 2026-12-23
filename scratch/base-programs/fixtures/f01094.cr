class Foo
end

module M
  def m
    1
  end
end

class Bar < Foo
  include M
end

class Baz < Foo
  include M
end

a = Bar.new.as(Foo)
if b = a.as?(M)
  b.m
else
  nil
end
