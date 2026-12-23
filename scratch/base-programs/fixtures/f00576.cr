class Foo
  @@foo : Int32?
  @@foo = Foo.bar

  def self.bar
    @@foo
  end

  def self.foo
    @@foo
  end
end

Foo.foo
