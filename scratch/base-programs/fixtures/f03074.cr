class Foo
  @@foo : Int32
  @@foo = begin
    a = 1
    b = 2
    a &+ b
  end

  def self.foo
    @@foo
  end
end

Foo.foo
