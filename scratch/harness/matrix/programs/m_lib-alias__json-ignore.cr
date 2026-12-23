require "json"
annotation Mark
end

lib LibBox
  @[JSON::Field(ignore: true)]
  alias Size = Int32
end

puts LibBox::Size.new(1)
