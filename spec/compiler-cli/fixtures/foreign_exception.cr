# crystal: strict
lib LibHost
  fun catch_in_host(callback : Void* ->) : Bool
  fun search_from_host(callback : UInt64 ->) : Void

  @[Raises]
  fun throw_in_host(original : Void*) : NoReturn

  @[Raises]
  fun search_without_handler(exception_class : UInt64) : Bool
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

private def search_without_handler(exception_class : UInt64) : Nil
  STDOUT.print exception_class, " "
  STDOUT.print "end " if LibHost.search_without_handler(exception_class)
rescue
  STDOUT.print "bare rescue "
ensure
  STDOUT.print "ensure\n"
end

case ARGV.first
when "nested"
  STDOUT.print LibHost.catch_in_host(->nested_handlers(Void*)) ? "host\n" : "lost\n"
when "rescue"
  STDOUT.print LibHost.catch_in_host(->throw_from_rescue(Void*)) ? "host\n" : "lost\n"
  STDOUT.print LibHost.catch_in_host(->rescue_only(Void*)) ? "host\n" : "lost\n"
when "search"
  LibHost.search_from_host(->search_without_handler(UInt64))
end
