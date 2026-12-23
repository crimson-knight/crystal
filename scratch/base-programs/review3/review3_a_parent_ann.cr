class Base
  annotation Foo
  end
end
class Sub < Base
  @[Foo]
end
p 1
