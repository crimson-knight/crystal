macro foo
  {{yield}}
end

foo do
  # doc comment
  def test
  end
end
