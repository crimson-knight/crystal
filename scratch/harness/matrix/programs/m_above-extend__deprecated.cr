require "json"
annotation Mark
end

module Shelf
  @[Deprecated("use other")]
  extend self

  def size
    2
  end
end

puts Shelf.size
