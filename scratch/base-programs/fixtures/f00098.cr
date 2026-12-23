class Foo
  class Bar
    def self.baz
      1
    end
  end
end

alias Baz = Foo

Baz::Bar.baz
