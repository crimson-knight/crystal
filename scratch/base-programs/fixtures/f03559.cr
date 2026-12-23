class Object
  def foo : Int32
    {{ @type }}
    1
  end
end

class Type
end

class ModuleType < Type
  def foo
    2
  end
end

class Type1 < ModuleType
end

class Type2 < Type
end

t = Type1.new || Type2.new
t.foo
