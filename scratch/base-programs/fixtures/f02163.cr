def foo(&)
  yield
end
class Foo
  @x : Int32
  def initialize(value)
    foo do
      @x = value
    end
  end
end
