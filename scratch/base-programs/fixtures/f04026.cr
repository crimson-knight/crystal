def wide(flag : Bool) : Int128 | Nil
  flag ? 1_i128 : nil
end

def mixed(choice : Int32) : Int64 | Float64 | Bool
  choice == 0 ? 1_i64 : (choice == 1 ? 2.0 : true)
end

wide(true)
mixed(0)
