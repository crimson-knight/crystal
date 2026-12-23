@[NoInline]
def fail_with(value)
  raise "boom #{value}" if value > 0
  value
end

@[NoInline]
def call_failing(value)
  fail_with(value + 1) + 1
end

begin
  call_failing(ARGV.size)
rescue ex
  ex.backtrace.each { |frame| puts frame }
end
