class Foo
  def self.foo
    1
  end

  @@x = self.foo.as(Int32)

  def self.x
    @@x
  end
end

Foo.x
