class Foo(T)
  def initialize(@foo : T)
  end
end

class Bar
  def bar : Foo(String)
    {{ @type }}
    Foo.new(3)
  end
end

Bar.new.bar
