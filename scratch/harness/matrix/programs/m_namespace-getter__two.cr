require "json"
annotation Mark
end

module Space
  annotation Mark
  end

  class Box
    include JSON::Serializable

    @[Mark(1)]
    @[JSON::Field(key: "renamed")]
    @size : Int32 = 2

    def initialize
    end

    def self.names
      {% for var in @type.instance_vars %}
        puts "{{var.name}} {{var.annotations(Mark).size}} {{var.annotations(::Mark).size}} {{var.annotations(JSON::Field).size}}"
      {% end %}
    end
  end
end

puts Space::Box.new.to_json
Space::Box.names
