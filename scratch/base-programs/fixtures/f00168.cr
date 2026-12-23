annotation Ann; end

def foo(
  id : Int32,
  @[Ann] &block : Int32 ->
)
  yield 10
end

{% if @top_level.methods.find(&.name.==("foo")).block_arg.annotation(Ann) %}
  1
{% else %}
  'a'
{% end %}
