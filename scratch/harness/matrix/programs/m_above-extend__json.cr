require "json"
annotation Mark
end

module Shelf
  @[JSON::Field(key: "renamed")]
  extend self

  def size
    2
  end
end

puts Shelf.size
