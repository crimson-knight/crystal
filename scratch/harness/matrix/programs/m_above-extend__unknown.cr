require "json"
annotation Mark
end

module Shelf
  @[NoSuchName]
  extend self

  def size
    2
  end
end

puts Shelf.size
