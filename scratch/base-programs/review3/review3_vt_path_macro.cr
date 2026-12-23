module Notes
  annotation Tag
  end
  macro note
    @[Tag]
    y = 1
  end
end
def go
  Notes.note
  1
end
p go
