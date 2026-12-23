require "json"
annotation Mark
end

private module Hidden
  annotation Mark
  end

  class Box
    @[Mark(1)]
    @[JSON::Field(key: "renamed")]
    @size : Int32 = 2

    def self.names
      {% for var in @type.instance_vars %}
        puts "{{var.name}} {{var.annotations(Mark).size}} {{var.annotations(::Mark).size}}"
      {% end %}
    end
  end
end

Hidden::Box.new
Hidden::Box.names
