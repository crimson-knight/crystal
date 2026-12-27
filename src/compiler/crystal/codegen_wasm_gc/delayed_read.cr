# crystal: strict

# The place supplying a by-value operand can outlive its evaluation.
# Keep this decision independent of the AST visitor and the Wasm emitter.
module Crystal::WasmGC::DelayedRead
  # How the emitter obtains the operand at the transfer point.
  enum Choice : UInt8
    Snapshot
    Home
    Unproven
  end

  # The five sites with delayed transfer semantics.
  enum Site : UInt8
    Argument
    Receiver
    YieldArgument
    Exit
    Handler
  end

  # A fixed local cannot be assigned anywhere in its lexical scope.
  # A composite has no address the emitter can recover at the transfer.
  enum Origin : UInt8
    Unknown
    Fresh
    Fixed
    Place
    Composite
  end

  # Separate means every effect was accounted for and none reaches the
  # selected place. A replaced parent can detach a previously saved field.
  enum Interval : UInt8
    Unknown
    Quiet
    Separate
    Write
    ReplacedParent
    Callback
  end

  # The original tag alone can select an overload. A payload may need
  # two conversions, for instance a method return followed by a block join.
  struct Consumer
    # Whether selection alone exhausts all uses of the value.
    getter? tag_only : Bool
    # Whether both conversions preserve the place up to the transfer.
    getter? exact : Bool
    # Whether every observable replacement has a usable representation.
    getter? compatible : Bool

    # Derives all three facts from the transfer before emitting a branch.
    def initialize(site : Site, source : Type, intermediate : Type, result : Type, *,
                   observes : Bool, @compatible : Bool, in_block : Bool = false)
      @exact = source == intermediate && intermediate == result && !in_block
      @tag_only = !observes && (site.argument? || site.receiver? || site.yield_argument?)
    end
  end

  # A saved tag is independent of all later payload writes. Only a live
  # place with both conversions unchanged can supply a replaced payload.
  def self.decide(value : Origin, interval : Interval, consumer : Consumer) : Choice
    return Choice::Unproven if value.unknown? || interval.unknown?
    return Choice::Snapshot if interval.quiet? || value.fresh? || consumer.tag_only?
    return Choice::Snapshot if value.fixed? && interval.callback?
    return Choice::Snapshot if interval.separate? && (value.place? || value.composite?)
    return Choice::Home if value.place? && interval.write? && consumer.exact? && consumer.compatible?
    Choice::Unproven
  end

  # Exact node classes keep a newly introduced AST subclass outside both
  # positive lists until its lowering and its children have been checked.
  enum Syntax : UInt8
    Unknown
    Literal
    Local
    Field
    Sequence
    Conditional
    Wrapper
    Call
    Assignment
    Declaration
    Rescue
    Handler
    Yield
    Control

    # A quiet container also requires quiet children.
    def quiet? : Bool
      literal? || local? || field? || sequence? || conditional? || wrapper?
    end

    # All other recognized roots need a separate proof of their origin.
    def origin : Origin
      return Origin::Unknown if unknown?
      return Origin::Fresh if literal?
      Origin::Composite
    end
  end

  # The visitor checks every child of a quiet container separately.
  def self.syntax(kind : ASTNode.class) : Syntax
    return Syntax::Literal if kind == Nop || kind == NilLiteral || kind == BoolLiteral ||
                              kind == NumberLiteral || kind == CharLiteral || kind == StringLiteral
    return Syntax::Local if kind == Var || kind == DocumentedVar
    return Syntax::Field if kind == InstanceVar
    return Syntax::Sequence if kind == Expressions
    return Syntax::Conditional if kind == If
    return Syntax::Wrapper if kind == FileNode || kind == VisibilityModifier
    return Syntax::Call if kind == Call
    return Syntax::Assignment if kind == Assign
    return Syntax::Declaration if kind == TypeDeclaration
    return Syntax::Rescue if kind == Rescue
    return Syntax::Handler if kind == ExceptionHandler
    return Syntax::Yield if kind == Yield
    return Syntax::Control if kind == While || kind == Block || kind == Arg || kind == ProcLiteral ||
                              kind == Def || kind == Next || kind == Return || kind == Break ||
                              kind == IsA || kind == RespondsTo || kind == Not || kind == Unreachable ||
                              kind == Path || kind == Generic || kind == Underscore
    Syntax::Unknown
  end
end
