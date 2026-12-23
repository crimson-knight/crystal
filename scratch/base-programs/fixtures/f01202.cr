class Foo
  def x
    x = @x ||= 1
  end
end

Foo.new.@x
