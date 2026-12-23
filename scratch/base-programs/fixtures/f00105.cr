annotation Foo
end

@[Foo]
module Moo
end

{% if (pos_args = Moo.annotation(Foo).args) && pos_args.is_a? TupleLiteral && pos_args.empty? %}
  1
{% else %}
  'a'
{% end %}
