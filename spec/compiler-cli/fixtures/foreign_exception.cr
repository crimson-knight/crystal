# crystal: strict
lib LibHost
  fun catch_in_host(callback : Void* ->) : Bool
  fun matches_native_search(exception_class : UInt64, callback : Void* -> UInt32) : Bool

  @[Raises]
  fun throw_in_host(original : Void*) : NoReturn

  @[Raises]
  fun search_without_handler(header : Void*) : UInt32
end

private def nested_handlers(original : Void*) : Nil
  begin
    STDOUT.print "throw "
    LibHost.throw_in_host(original)
  rescue error
    STDOUT.print "named rescue "
  ensure
    STDOUT.print "inner "
  end
rescue
  STDOUT.print "bare rescue "
ensure
  STDOUT.print "outer "
end

private def throw_from_rescue(original : Void*) : Nil
  raise "crystal"
rescue error
  STDOUT.print error.message, " "
  LibHost.throw_in_host(original)
ensure
  STDOUT.print "ensure "
end

private def rescue_only(original : Void*) : Nil
  STDOUT.print "throw "
  LibHost.throw_in_host(original)
rescue
  STDOUT.print "bare rescue "
end

private def throw_from_else(original : Void*) : Nil
  STDOUT.print "body "
rescue
  STDOUT.print "rescue "
else
  STDOUT.print "else "
  LibHost.throw_in_host(original)
ensure
  STDOUT.print "ensure "
end

private def throw_from_nested_else(original : Void*) : Nil
  begin
    STDOUT.print "body "
  rescue
    STDOUT.print "rescue "
  else
    STDOUT.print "else "
    LibHost.throw_in_host(original)
  ensure
    STDOUT.print "inner "
  end
ensure
  STDOUT.print "outer "
end

private def throw_from_else_without_ensure(original : Void*) : Nil
  STDOUT.print "body "
rescue
  STDOUT.print "rescue "
else
  STDOUT.print "else "
  LibHost.throw_in_host(original)
end

private def return_from_else(original : Void*) : Nil
  STDOUT.print "body "
rescue
  STDOUT.print "rescue "
else
  STDOUT.print "else "
  return
ensure
  STDOUT.print "ensure "
  LibHost.throw_in_host(original)
end

private def break_from_else(original : Void*) : Nil
  while true
    begin
      STDOUT.print "body "
    rescue
      STDOUT.print "rescue "
    else
      STDOUT.print "else "
      break
    ensure
      STDOUT.print "ensure "
      LibHost.throw_in_host(original)
    end
  end
end

private def protected_search(header : Void*) : UInt32
  LibHost.search_without_handler(header)
rescue
  STDOUT.print "bare rescue "
  0_u32
ensure
  STDOUT.print "ensure "
end

private def search_without_handler(exception_class : UInt64) : Nil
  STDOUT.print exception_class, " "
  return unless LibHost.matches_native_search(exception_class, ->protected_search(Void*))

  # Foreign search must return before touching either a Crystal payload
  # or the frame's exception table.
  reason = __crystal_personality(1, LibUnwind::Action::SEARCH_PHASE, exception_class,
    Pointer(LibUnwind::Exception).null, Pointer(Void).null)
  STDOUT.print reason, " matched\n"
end

case ARGV.first
when "nested"
  STDOUT.print LibHost.catch_in_host(->nested_handlers(Void*)) ? "host\n" : "lost\n"
when "rescue"
  STDOUT.print LibHost.catch_in_host(->throw_from_rescue(Void*)) ? "host\n" : "lost\n"
  STDOUT.print LibHost.catch_in_host(->rescue_only(Void*)) ? "host\n" : "lost\n"
when "else"
  STDOUT.print LibHost.catch_in_host(->throw_from_else(Void*)) ? "host\n" : "lost\n"
  STDOUT.print LibHost.catch_in_host(->throw_from_nested_else(Void*)) ? "host\n" : "lost\n"
  STDOUT.print LibHost.catch_in_host(->throw_from_else_without_ensure(Void*)) ? "host\n" : "lost\n"
when "leave_else"
  STDOUT.print LibHost.catch_in_host(->return_from_else(Void*)) ? "host\n" : "lost\n"
  STDOUT.print LibHost.catch_in_host(->break_from_else(Void*)) ? "host\n" : "lost\n"
when "search"
  search_without_handler(1_u64)
  search_without_handler(UInt64::MAX)
end
