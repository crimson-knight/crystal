a = Foo.new.bar + 1

class Foo
  @bar = 1

  def bar
    @bar
  end
end

a
