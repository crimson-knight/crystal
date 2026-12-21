# crystal: strict
lib LibHost
  fun catch_in_host(callback : Void* ->) : Bool

  @[Raises]
  fun throw_in_host(original : Void*) : NoReturn

  @[Raises]
  fun search_without_handler(exception_class : UInt64) : LibUnwind::ReasonCode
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

private def protected_search(exception_class : UInt64) : LibUnwind::ReasonCode
  LibHost.search_without_handler(exception_class)
rescue
  STDOUT.print "bare rescue "
  LibUnwind::ReasonCode::HANDLER_FOUND
ensure
  STDOUT.print "ensure "
end

private def search_without_handler(exception_class : UInt64) : Nil
  STDOUT.print exception_class, " "
  result = protected_search(exception_class)
  return if result == LibUnwind::ReasonCode::HANDLER_FOUND

  # Foreign search must return before touching either a Crystal payload
  # or the frame's exception table.
  reason = __crystal_personality(1, LibUnwind::Action::SEARCH_PHASE, exception_class,
    Pointer(LibUnwind::Exception).null, Pointer(Void).null)
  STDOUT.print reason, " "

  # Linux AArch64's unwinder can return a different terminal code. Use
  # the same native call outside any local rescue as the control there.
  expected = if {{ flag?(:linux) && flag?(:aarch64) }}
               LibHost.search_without_handler(exception_class)
             else
               LibUnwind::ReasonCode::END_OF_STACK
             end
  STDOUT.print result == expected ? "matched\n" : "got #{result}, expected #{expected}\n"
end

case ARGV.first
when "nested"
  STDOUT.print LibHost.catch_in_host(->nested_handlers(Void*)) ? "host\n" : "lost\n"
when "rescue"
  STDOUT.print LibHost.catch_in_host(->throw_from_rescue(Void*)) ? "host\n" : "lost\n"
  STDOUT.print LibHost.catch_in_host(->rescue_only(Void*)) ? "host\n" : "lost\n"
when "search"
  search_without_handler(1_u64)
  search_without_handler(UInt64::MAX)
end
