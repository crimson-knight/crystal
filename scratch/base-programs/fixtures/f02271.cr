class Foo
end

class Bar < Foo
end

def test : Foo?
  if true
    Bar.new
  else
    nil
  end
end

test
