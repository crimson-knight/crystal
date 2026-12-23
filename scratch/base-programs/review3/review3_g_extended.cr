macro mark(name)
  @[{{name}}]
  def marked
  end
end
mark(Deprecated)

module Marks
  def mark(n)
    n + 100
  end
end
module Tool
  extend Marks
  def self.go
    mark(1)
  end
end
p Tool.go
