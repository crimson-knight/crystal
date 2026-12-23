require "prelude"

class First(T) < Array(T)
end

class Second
  @ary = Array { Array { 1 } }

  def ary
    @ary
  end
end

Second.new.ary
