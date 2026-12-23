require "json"

class Crate(T)
  @[Mark(1)]
  @size : T?

  def names
    {% for var in @type.instance_vars %}
      puts "{{var.name}} {{var.annotations(Mark).size}} {{var.annotations(JSON::Field).size}}"
    {% end %}
  end
end

Crate(Int32).new.names

annotation Mark
end
