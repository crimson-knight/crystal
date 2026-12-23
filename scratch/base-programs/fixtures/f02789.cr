class Foo
  @@x : Int64 = 10

  def self.x
    @@x
  end
end

Foo.x
