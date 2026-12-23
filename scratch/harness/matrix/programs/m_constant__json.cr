require "json"
annotation Mark
end

@[JSON::Field(key: "renamed")]
LIMIT = 3

puts LIMIT
{% puts LIMIT %}
