class Foo
  def self.foo : self
    {{ @type }}
    Foo.new
  end
end
Foo.foo
