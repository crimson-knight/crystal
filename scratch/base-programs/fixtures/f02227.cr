class Foo
  def self.foo(x : self)
    x
  end
end

Foo.foo Foo.new
