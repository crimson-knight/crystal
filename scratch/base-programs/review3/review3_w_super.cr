macro mark(name)
  @[{{name}}]
  def marked
  end
end
mark(Deprecated)

class Foo
  def mark(name)
    name + 100
  end
end

class Base
  def configure(&)
    with Foo.new yield
  end
end
class Sub < Base
  def configure(&)
    super { mark(1) }
  end
end
p Sub.new.configure { 1 }
