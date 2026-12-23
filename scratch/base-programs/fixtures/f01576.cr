macro foo
  {{yield}}
end

foo do
  def bar
    1
  end
end

bar
