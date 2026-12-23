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
end

class Bar < Foo
end

obj = Obj.new
obj.tuple = {foo: Bar.new}
obj.tuple
