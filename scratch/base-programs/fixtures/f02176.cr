macro foo
  {{ yield }}
end

class Foo
end

class Bar
  @x : Foo
  def initialize(value : ::Foo)
    @x = value
  end
end
