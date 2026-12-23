class Foo
  def self.foo
    @@foo = 1
    @@foo
  end
end

Foo.foo
