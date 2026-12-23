class Foo
  @@x = "world"

  def self.x
    @@x
  end
end

Foo.x
