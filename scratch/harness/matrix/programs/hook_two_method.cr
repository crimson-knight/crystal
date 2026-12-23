annotation Tag
end

class Row
  macro method_added(method)
    {% if method.name.stringify == "read" %}
      def other
        2
      end
    {% end %}
  end

  @[Tag]
  @[AlwaysInline]
  def read(x : Int32) : Int32
    x
  end

  def report
    {% for ivar in @type.instance_vars %}
      puts {{ ivar.name.stringify }}, {{ ivar.annotation(Tag) ? "tag" : "plain" }}
    {% end %}
  end
end

puts Row.new.read(1)
Row.new.report
