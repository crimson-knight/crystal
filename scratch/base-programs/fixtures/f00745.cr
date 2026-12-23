require "prelude"

module Foo
  def lookup_matches(x = 1)
    1
  end
end

module Bar
  include Foo
end

abstract class Type
end

abstract class CType < Type
end

abstract class MType < CType
  include Bar
end

class NonGenericMType < MType
end

class GenericMType < MType
end

b = [] of Type
b.push NonGenericMType.new
b.push GenericMType.new
b[0].lookup_matches
