class Foo
  def self.foo
    @@x = Bar.new
  end
end

Foo.foo
