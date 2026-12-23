require "json"
annotation Mark
end

class Crate(T)
  @[Deprecated("use other")]
  @size : T?

  def names
    {% for var in @type.instance_vars %}
      puts "{{var.name}} {{var.annotations(Mark).size}} {{var.annotations(JSON::Field).size}}"
    {% end %}
  end
end

Crate(Int32).new.names
