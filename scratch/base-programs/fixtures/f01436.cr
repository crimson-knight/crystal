require "prelude"

class First(K, V) < Hash(K, V)
end

class Second
  @hash = {} of Hash(Int32, Int32) => Int32

  def hash
    @hash
  end
end

Second.new.hash
