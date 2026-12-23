  #     class Foo
  #       def foo
  #         nil
  #       end
  #     end

  #     class Bar(T) < Foo
  #       def initialize(x : T)
  #         @x = x
  #       end

  #       def foo
  #         @x
  #       end
  #     end

  #     def coco(x)
  #       x.foo
  #     end

  #     a = Foo.new || Bar.new(1)
  #     b = coco(a)

  #     a2 = Foo.new || Bar.new('a')
  #     b2 = coco(a2)
  #     CRYSTAL
  # end

  it "finds overloads of union of virtual, class and nil" do
    assert_type(<<-CRYSTAL) { union_of(int32, float64) }
class Foo
end

class Bar < Foo
end

def foo(x : Reference)
  1
end

def foo(x : Value)
  1.5
end

f = Foo.new || Bar.new || Reference.new || nil
foo(f)
