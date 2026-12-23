require "json"
annotation Mark
end

@[Mark(1)]
@[JSON::Field(key: "renamed")]
private class Hidden
end

puts Hidden.new.class
