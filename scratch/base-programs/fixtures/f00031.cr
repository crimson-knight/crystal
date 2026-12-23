module B
  abstract def x
end

module C
  def x
    :x
  end
end

class A
  include C
  include B
end
