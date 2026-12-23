class Class
  def name : String
    {{ @type.name.stringify }}
  end
end

class Foo
end

class Bar < Foo
end

class Gen(T)
end

NamedTuple(x: Foo).name
