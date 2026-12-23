class Foo
  @@x : Int32
  @@x = 1

  def self.x=(x)
    @@x = x
  end
end

Foo.x = true
