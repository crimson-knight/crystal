macro mark(name)
  @[{{name}}]
  def marked
  end
end
mark(Deprecated)

module Holder
  extend self
  def mark(n)
    n + 100
  end
  def go
    Holder.mark(1)
  end
end
p Holder.go
