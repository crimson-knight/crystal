require "json"
annotation Mark
end

class Box
  include JSON::Serializable

  property first : Int32 = 1
  {% for name in %w(size width) %}
    @[Mark(1)]
    @[JSON::Field(key: "renamed")]
    getter({{name.id}}) { 5 }
  {% end %}

  def initialize
  end

  def self.read_back
    {% begin %}
      {% for ann in [JSON::Field, Deprecated, Mark] %}
        puts "type {{ann}} {{@type.annotations(ann).map(&.stringify).join(";").id.gsub(/"/, "'")}}"
        {% for var in @type.instance_vars %}
          puts "var {{var.name}} : {{var.type}} {{ann}} {{var.annotations(ann).map(&.stringify).join(";").id.gsub(/"/, "'")}}"
        {% end %}
        {% for a_def in @type.methods + @type.class.methods %}
          puts "def {{a_def.name}} {{ann}} {{a_def.annotations(ann).map(&.stringify).join(";").id.gsub(/"/, "'")}}"
          {% for arg in a_def.args %}
            puts "arg {{arg.name}} {{ann}} {{arg.annotations(ann).map(&.stringify).join(";").id.gsub(/"/, "'")}}"
          {% end %}
        {% end %}
      {% end %}
    {% end %}
  end
end

box = Box.new
puts box.size
puts box.to_json
Box.read_back
