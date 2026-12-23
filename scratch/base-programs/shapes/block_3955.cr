macro mark(name = Deprecated)
  @[{{ name }}]
  y = 1
end

class Foo
  def mark
    3
  end

  def self.go
    [1].each { mark }
    1
  end
end
