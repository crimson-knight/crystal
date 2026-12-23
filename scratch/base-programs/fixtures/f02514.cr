struct Union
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
Union(Int32, String).types
