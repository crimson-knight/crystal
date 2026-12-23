annotation Ann; end

def foo(
  id : Int32,
  @[Ann] **nums
)
end

{% if @top_level.methods.find(&.name.==("foo")).double_splat.annotation(Ann) %}
  1
{% else %}
  'a'
{% end %}
