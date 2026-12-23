module Notes
  annotation Tag
  end
  macro note
    @[::Notes::Tag]
    y = 1
  end
end
def go
  [1].each { Notes.note }
  1
end
p go
