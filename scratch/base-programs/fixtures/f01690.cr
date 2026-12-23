macro foo
  {% [{1, 2}, {3, 4}].each { |(k, v)| k } %}
end

foo
foo
