class Foo
  class Bar
  end

  @@x = Bar.new

  def self.x
    @@x
  end
end

Foo.x
