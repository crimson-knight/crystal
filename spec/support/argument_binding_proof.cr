# crystal: strict

# Generate a solver question from the cases observed by a spec. Distinct
# spellings can supply the same facts. Keep one copy of each answer, including
# conflicting answers for otherwise identical inputs.
module ArgumentBindingProof
  # Ask whether any of *observations* contradicts *rule*. The parameter order
  # in *facts* is the order used by each observation in *violation*.
  def self.question(rule : String, facts : String, violation : String, observations : Array(String)) : String
    parameters = facts.split.map { |name| "(#{name} Bool)" }.join(" ")
    <<-SMT
      ; #{rule}
      (set-logic QF_UF)
      (define-fun violates (#{parameters}) Bool
        #{violation})
      (assert (or
        #{observations.uniq.sort!.join("\n  ")}))
      (check-sat)
      SMT
  end
end
