class Baz
end

class Moo::Baz::B
  def self.foo
    1
  end
end

Moo::Baz::B.foo
