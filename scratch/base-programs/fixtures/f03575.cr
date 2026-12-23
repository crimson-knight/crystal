struct Tuple
  def foo
    {{ @type.type_vars.first.name.stringify }}
  end
end
{1, 2, 3}.foo
