def test
  foo = 1 if 1
  return 1 unless foo && foo
  foo
end

test
