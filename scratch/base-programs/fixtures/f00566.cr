class Foo
  def self.foo
    @@x, @@y = Bar.method
  end

  def self.x
    @@x
  end
end

class Bar
  def self.method : {Int32, Bool}
    {1, true}
  end
end

Foo.x
