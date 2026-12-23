require "json"
annotation Mark
end

module Shelf
  extend self

  def size
    2
  end
end

puts Shelf.size
