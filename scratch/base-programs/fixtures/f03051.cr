class Foo
  @@id = 0
  @id : Int32 = (@@id &+= 1)

  def id
    @id
  end
end

Foo.new.id &+ Foo.new.id
