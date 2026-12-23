require "prelude"

class First(T) < Array(T)
end

class Second
  @ary = [] of Array(Int32)

  def ary
    @ary
  end
end

Second.new.ary
