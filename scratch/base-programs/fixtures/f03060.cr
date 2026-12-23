struct Nil; def to_i; 0; end; end

class Foo
  @@foo = nil

  def self.foo
    @@foo
  end
end

Foo.foo.to_i
