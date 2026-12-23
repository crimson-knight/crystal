alias Foo = Deprecated
def unused
  @[Nothing::Foo]
  1
end
class Row
  def read
    1
  end
  @[Nothing::Foo]
end
puts 1
