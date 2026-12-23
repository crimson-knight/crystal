class Foo
  def x
    @x ||= 1
  end
end

Foo.new.@x
