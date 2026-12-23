private class Foo
  @@x = 1

  def self.x
    @@x
  end
end

Foo.x
