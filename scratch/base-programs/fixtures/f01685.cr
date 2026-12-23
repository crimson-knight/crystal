abstract class Foo
  {% begin %}
    def self.new
      allocate
    end
  {% end %}
end

Foo.new
