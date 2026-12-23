class Foo
  @@foo : Int32?
  @@foo = 42

  @@bar : Int32?
  @@bar = @@foo

  def self.bar
    @@bar
  end
end

Foo.bar || 10
