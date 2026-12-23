class Foo
  {% begin %}
    @@x = 1
  {% end %}

  def self.x
    @@x
  end
end

Foo.x
