require "json"
annotation Mark
end

module Shelf
  @[Mark(1)]
  extend self

  def size
    2
  end
end

puts Shelf.size
