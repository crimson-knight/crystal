macro mark(name)
  @[{{name}}]
  def marked
  end
end
mark(Deprecated)

def go
  mark(Deprecated)
end
