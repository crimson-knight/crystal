annotation Ann; end

def foo(
  id : Int32,
  @[Ann] *nums : Int32
)
end

{% if @top_level.methods.find(&.name.==("foo")).args[1].annotation(Ann) %}
  1
{% else %}
  'a'
{% end %}
