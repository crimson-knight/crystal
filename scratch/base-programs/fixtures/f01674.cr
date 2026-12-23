class Foo
  macro foo
    {{Baz}}
  end
end

class Bar
  def self.foo
    Foo.foo
  end

  class Baz
  end
end

Bar.foo
