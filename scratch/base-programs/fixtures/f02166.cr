alias BasicObject = Array(BasicObject) | Hash(String, BasicObject)
class Foo
  def initialize(value : ::Hash(::String, ::BasicObject) = Hash(String, BasicObject).new)
    @x = value
  end
end
