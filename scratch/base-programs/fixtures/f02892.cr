class Foo
  @@x = 0

  def self.bar
    i = 0
    while i < 2
      yield i
      i &+= 1
    end
    @@x
  end

  def self.foo(x)
    if x == 0
      bug = "Hello"
    end

    if bug
      @@x &+= 1
    end

    yield
  end

end

Foo.bar do |z|
  Foo.foo(z) { }
end
