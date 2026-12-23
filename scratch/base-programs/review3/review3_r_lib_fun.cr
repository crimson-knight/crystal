macro mark(name)
  @[{{name}}]
  def marked
  end
end
mark(Deprecated)

lib LibFoo
  fun mark = abs(x : Int32) : Int32
end
def go
  LibFoo.mark(1)
end
p go
