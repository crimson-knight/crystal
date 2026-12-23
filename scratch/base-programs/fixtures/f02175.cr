macro foo
  {{yield}}
end
foo do
  class Foo
  end
end
class Bar
  @x : Foo
  def initialize(value)
    @x = value
  end
end
