@[Deprecated("use New")]
class Old
end
@[Deprecated("no")]
annotation Mine
end
@[Mine]
class Row
  @[Mine]
  def read(@[Deprecated] n : Int32 = 1)
    n
  end
end
@[Deprecated]
SIZE = 4
puts Row.new.read(2)
puts SIZE
Old.new
