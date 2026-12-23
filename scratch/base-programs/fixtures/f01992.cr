class Foo
  def x
  end

  def x
    previous_def(1)
  end
end

Foo.new.x
