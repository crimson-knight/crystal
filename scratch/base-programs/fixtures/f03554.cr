macro foo
  def bar
    {{@type.name.stringify}}
  end
end

class Foo
  foo
end

Foo.new.bar
