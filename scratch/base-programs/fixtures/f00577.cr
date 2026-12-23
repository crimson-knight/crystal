class Foo
  def self.x
    @@x = 1
    @@x
  end
end

Foo.x
