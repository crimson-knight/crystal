class A
end

class Foo
  @[Primitive(:foo)]
  def foo : A
  end
end

class Bar::A < Foo
end

Bar::A.new.foo
