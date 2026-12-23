class Obj
  def initialize
    @tuple = {foo: Foo.new}
  end

  def tuple=(@tuple)
  end

  def tuple
    @tuple
  end
end

class Foo
  def bar
    21
  end
end

class Bar < Foo
  def bar
    42
  end
end

obj = Obj.new
obj.tuple = {foo: Bar.new}
obj.tuple[:foo].bar
