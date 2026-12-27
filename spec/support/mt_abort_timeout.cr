# crystal: strict

{% skip_file if flag?(:without_mt) %}

require "spec"
require "./example_timeout"

module Spec::MTAbortTimeout
  # Run one example under the limit selected from its own and inherited tags.
  # The runner uses the full interval. The expiry spec shortens only the wait.
  def self.watch(example : Spec::Example::Procsy, &interval : Time::Span -> Time::Span) : Nil
    definition = example.example
    limit = interval.call(Spec::ExampleTimeout.for_tags(definition.all_tags))
    # A late result must be able to finish after the timer has won.
    done = Channel(Exception?).new(1)

    {% begin %}
    spawn({% if flag?(:preview_mt) && !flag?(:execution_context) %}same_thread: true{% end %}) do
      example.run
    rescue error
      done.send(error)
    else
      done.send(nil)
    end
    {% end %}

    select
    when error = done.receive
      raise error if error
    when timeout(limit)
      failure = Spec::AssertionFailed.new("spec timed out after #{limit}", definition.file, definition.line)
      definition.parent.report(:fail, definition.description, definition.file, definition.line, limit, failure)
    end
  end
end

Spec.around_each do |example|
  Spec::MTAbortTimeout.watch(example) { |limit| limit }
end
