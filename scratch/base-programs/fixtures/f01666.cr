macro global
  1
end

class Foo
  def global
    'a'
  end

  def bar
    global
  end
end

Foo.new.bar
