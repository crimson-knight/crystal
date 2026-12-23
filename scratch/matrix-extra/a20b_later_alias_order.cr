class Row
  def read : LaterType
    5
  end
  @[Deprecated("old")]
  def old : LaterType
    6
  end
end
alias LaterType = Second
alias Second = Int32
puts Row.new.read
puts Row.new.old
