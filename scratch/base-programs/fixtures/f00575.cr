class Bar
  @@x : Baz = Foo.x

  def self.x
    @@x
  end
end

class Foo
  @@x = Baz.new

  def self.x
    @@x
  end
end

class Baz
  def y
    1
  end
end

Bar.x.y
