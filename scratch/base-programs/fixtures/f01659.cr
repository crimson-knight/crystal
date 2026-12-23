macro foo
  class Foo
    def self.foo
      1
    end
  end
end

private foo

Foo.foo
