require "json"

private module Hidden
  annotation Mark
  end

  class Box
    @[Mark(1)]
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

annotation Mark
end
