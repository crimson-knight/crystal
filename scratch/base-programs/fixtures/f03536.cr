macro foo
  def x
    1 &+ 2
  end
end

macro bar
  foo
end

bar
x
