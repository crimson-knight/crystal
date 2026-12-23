def foo(x : String)
end

class Foo
  def self.bar
    foo 1
  end
end

Foo.bar
