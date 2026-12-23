require "json"
annotation Mark
end

class Crate(T)
  @[Mark(1)]
  @[JSON::Field(key: "renamed")]
  @size : T?

  def names
    {% for var in @type.instance_vars %}
      puts "{{var.name}} {{var.annotations(Mark).size}} {{var.annotations(JSON::Field).size}}"
    {% end %}
  end
end

Crate(Int32).new.names
