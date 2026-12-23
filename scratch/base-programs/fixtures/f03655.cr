class Foo
  def foo
    {{@type.id.stringify}}
  end
end

class Bar < Foo
end

(Foo.new || Bar.new).foo
