class Foo
  def foo : Int32
    {{ @type }}
    1
  end
end

class Bar < Foo
  Int32 = 2
end

Bar.new.foo
