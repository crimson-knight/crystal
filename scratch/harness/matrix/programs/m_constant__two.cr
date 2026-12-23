require "json"
annotation Mark
end

@[Mark(1)]
@[JSON::Field(key: "renamed")]
LIMIT = 3

puts LIMIT
{% puts LIMIT %}
