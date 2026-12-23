def foo
  if true
    begin
      ->{""}
    rescue
      return ->{}
    end
  end
end

foo
