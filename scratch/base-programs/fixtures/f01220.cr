class Foo
  def foo
    @x = 1
  end

  def foo
    previous_def
    @x = 'a'
  end

  def x
    @x
  end
end

Foo.new.x
