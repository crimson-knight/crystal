def bar
end

class Foo
  def bar
    super
  end
end

Foo.new.bar
