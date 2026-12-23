def test
  b = nil

  begin
  rescue
    b ? return 1 : return 2
  end

  b
end

test
