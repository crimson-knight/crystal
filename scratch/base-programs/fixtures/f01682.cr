{% begin %}
  {% verbatim do %}
    {%
      name = "FOO"
      "\#{get_env(#{name})}"
    %}
  {% end %}
{% end %}
