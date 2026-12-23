require "json"
annotation Mark
end

class Box
  @[Mark(1)]
  @[JSON::Field(key: "renamed")]
  @size : Int32 = 2

  annotation Mark
  end

  def self.names
    {% for var in @type.instance_vars %}
      puts "{{var.name}} {{var.annotations(Mark).size}} {{var.annotations(::Mark).size}}"
    {% end %}
  end
end

Box.new
Box.names
