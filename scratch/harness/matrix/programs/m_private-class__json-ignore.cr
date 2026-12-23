require "json"
annotation Mark
end

@[JSON::Field(ignore: true)]
private class Hidden
end

puts Hidden.new.class
