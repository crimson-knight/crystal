annotation Mark
end
macro note(value)
  @[Mark({{ value }})]
end
class Row
  note 1
  def a
    1
  end
  note(2)
  getter b = 2
  note 3
  {% if flag?(:never) %}
    def c
    end
  {% end %}
  def d
    4
  end
end
puts {{ Row.methods.map { |m| [m.name.stringify, m.annotation(Mark) ? m.annotation(Mark)[0] : 0] }.stringify }}
