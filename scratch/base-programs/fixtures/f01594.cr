class Foo
  def foo : self
    {{ @type }}
    self
  end
end

class Bar < Foo
end

Bar.new.foo
