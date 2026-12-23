annotation Foo
end

@[Foo]
module Moo
end

{% if (args = Moo.annotation(Foo).named_args) && args.is_a? NamedTupleLiteral && args.empty? %}
  1
{% else %}
  'a'
{% end %}
