class Obj
  def initialize
    @tuple = {Foo.new}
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
obj.tuple = {Bar.new}
obj.tuple
