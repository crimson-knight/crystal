macro mark(name)
  @[{{name}}]
  def marked
  end
end
mark(Deprecated)

def configure(&)
  with 1 yield
end
def go
  configure { mark(Deprecated) }
end
