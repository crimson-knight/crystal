macro tagged(name)
  @[{{name}}]
  def tagged_method
  end
end
tagged(Deprecated)
private def tagged(name)
  name + 100
end
private def go
  tagged(1)
end
p go
