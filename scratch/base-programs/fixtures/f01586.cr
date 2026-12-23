  macro macro_raise_on(arg)
    {% arg.raise "OH NO" %}
  end

  macro_raise_on 123
