struct Proc
  def self.new(&block : self)
    block
  end
end

class Session; end

alias CmdHandler = Proc(Session, Int32)

class Session
  def foo
    1
  end
end

class SmtpSession < Session
  def foo
    2
  end
end

cmd = CmdHandler.new { |s| s.foo }
cmd.call(SmtpSession.new)
