class Foo
  @@x = uninitialized Int32

  def self.x
    @@x
  end
end

Foo.x
