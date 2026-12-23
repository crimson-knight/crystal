require "json"
annotation Mark
end

class Crate(T)
  @[JSON::Field(ignore: true)]
  @size : T?

  def names
    {% for var in @type.instance_vars %}
      puts "{{var.name}} {{var.annotations(Mark).size}} {{var.annotations(JSON::Field).size}}"
    {% end %}
  end
end

Crate(Int32).new.names
