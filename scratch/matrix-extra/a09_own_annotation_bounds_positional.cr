module Geo
  annotation Bounds
  end
  @[Bounds(1, 2, name: "a")]
  class Row
    @[Bounds]
    @width : Int32 = 1
    @[Bounds("x")]
    def width(@[Bounds] n : Int32 = 1)
      @width + n
    end
    macro finished
      {% for ivar in @type.instance_vars %}
      {% end %}
    end
    def report
      {% for m in @type.methods %}
        {% if a = m.annotation(Bounds) %}
          puts {{ a.args.size }}
        {% end %}
      {% end %}
      {% for ivar in @type.instance_vars %}
        puts {{ ivar.annotation(Bounds) ? 1 : 0 }}
      {% end %}
    end
  end
end
Geo::Row.new.report
puts Geo::Row.new.width
