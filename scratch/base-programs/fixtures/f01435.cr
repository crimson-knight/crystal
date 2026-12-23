require "prelude"

class First(K, V) < Hash(K, V)
end

class Second
  @hash = Hash { Hash { 1 => 2 } => 3 }

  def hash
    @hash
  end
end

Second.new.hash
