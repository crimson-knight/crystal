class Foo
  def foo : self
    {{ @type }}
    self
  end
end

Foo.new.foo
