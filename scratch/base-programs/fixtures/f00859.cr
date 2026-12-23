struct Enum
  def self.foo
    1
  end
end

enum Foo
  A = 1
end

Foo.foo
