FOO = {} of String => String?

macro foo(x = {} of String => String)
  {% FOO["foo"] = x["foo"] %}
  {% x["foo"] = "foo" %}
end

foo
foo
{{ FOO["foo"] }}
