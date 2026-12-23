  macro macro_raise_on(arg)
    {% arg.raise "foo" %}
  end

  macro_raise_on :this
