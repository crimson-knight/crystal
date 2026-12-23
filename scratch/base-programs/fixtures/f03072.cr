class Foo
  @@x : Int32 = 42

  def self.x
    @@x
  end
end

Foo.x
