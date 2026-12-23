struct VaList
  @[Primitive(:va_arg)]
  def next(type)
  end
end

list = VaList.new
list.next(Int32)
