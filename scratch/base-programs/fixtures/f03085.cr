class Foo
  @@x = uninitialized Int32
  @@x = Foo.bar

  def self.bar
    if 1 == 2
      @@x
    else
      10
    end
  end

  def self.x
    @@x
  end
end

Foo.x
