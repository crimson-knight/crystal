struct Tuple
  def self.types
    {% begin %}
      {
        {% for type in T %}
          {{type}},
        {% end %}
      }
    {% end %}
  end
end
Tuple(Int32, String).types
