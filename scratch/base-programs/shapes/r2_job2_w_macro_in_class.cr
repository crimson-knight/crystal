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

class Table
  macro on_row
    with Foo.new yield
  end
  def rows(&)
    on_row
  end
  def go
    rows { mark(1) }
  end
end
p Table.new.go
