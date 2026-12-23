require "json"
annotation Mark
end

module Shelf
  @[JSON::Field(ignore: true)]
  extend self

  def size
    2
  end
end

puts Shelf.size
