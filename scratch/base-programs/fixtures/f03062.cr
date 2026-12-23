struct Nil; def to_i!; 0; end; end

class Foo
  def self.foo
    @@foo = 1
    @@foo
  end
end

Foo.foo.to_i!
