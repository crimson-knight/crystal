module Mod
  def add_def
    another
  end
end

abstract class ClassType
  include Mod

  def add_def
    super
  end
end

class NonGenericClassType < ClassType
end

class PrimitiveType < ClassType
  def another
    2
  end
end

class IntegerType < PrimitiveType
  def another
    3
  end
end

c = IntegerType.new || PrimitiveType.new
c.add_def
