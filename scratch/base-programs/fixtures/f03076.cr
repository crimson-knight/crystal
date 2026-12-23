class Foo
  @@foo : String? = nil

  def self.foo
    @@foo ||= "hello"
  end
end

Foo.foo
