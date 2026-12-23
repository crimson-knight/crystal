z = Foo.foo

class Foo
  @@foo = 10

  def self.foo
    pointerof(@@foo).value
  end
end

z
