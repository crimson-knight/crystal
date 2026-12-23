macro mark(name = Deprecated)
  @[{{ name }}]
  y = 1
end

module Marks
  def mark
    3
  end
end

class Foo
  include Marks

  def go
    mark
    1
  end
end
