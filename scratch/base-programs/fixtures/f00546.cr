class Foo
  @@x : Int32

  def self.x
    @@x
  end
end

Foo.x
