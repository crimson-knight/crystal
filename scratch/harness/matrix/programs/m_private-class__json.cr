require "json"
annotation Mark
end

@[JSON::Field(key: "renamed")]
private class Hidden
end

puts Hidden.new.class
