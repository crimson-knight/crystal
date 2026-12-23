class Foo
  @@a = 1

  def self.foo
    ->{ @@a }.call
  end
end

Foo.foo
