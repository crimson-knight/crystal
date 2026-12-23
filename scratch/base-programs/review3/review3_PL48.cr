macro mark(name)
  @[{{name}}]
  y = 1
end
class Row
  def mark(name)
    name + 1
  end
end
def run_with(&)
  with Row.new yield
end
run_with { p typeof(mark(1)) }
