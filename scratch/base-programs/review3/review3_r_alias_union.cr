macro mark(name)
  @[{{name}}]
  def marked
  end
end
mark(Deprecated)

alias IntOrNil = Int32 | Nil
def go(x : IntOrNil)
  x.nil? ? 1 : IntOrNil.name.size + mark2(1)
end
def mark2(n)
 n
end
p go(1)
