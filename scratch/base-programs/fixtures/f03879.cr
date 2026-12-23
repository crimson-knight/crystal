class Foo
  def initialize
    @x = 1
  end

  def bar
    @x
  end
end

class Foo
  def bar
    x = ->{ previous_def }
  end
end

Foo.new.bar.call
