annotation Ann; end

def foo(
  @[Ann] foo : Int32
)
end

{% if @top_level.methods.find(&.name.==("foo")).args.first.annotation(Ann) %}
  1
{% else %}
  'a'
{% end %}
