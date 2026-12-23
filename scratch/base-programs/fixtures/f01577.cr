macro foo
  {{yield 1}}
end

foo do |value|
  def bar
    {{value}}
  end
end

bar
