class Bar(T)
end

class Foo
  @@bar = Bar(self.class).new

  def self.bar
    @@bar
  end
end

Foo.bar
