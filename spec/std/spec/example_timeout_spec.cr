# crystal: strict

require "./spec_helper"
require "../../support/example_timeout"
require "../../support/mt_abort_timeout"

describe Spec::ExampleTimeout do
  describe ".for_tags" do
    it "keeps the ordinary limit for absent and unrelated tags" do
      Spec::ExampleTimeout.for_tags(Set(String).new).should eq(15_u8.seconds)
    end

    context "at the boundary" do
      it "gives one compile allowance even with multiple tags" do
        Spec::ExampleTimeout.for_tags(Set{"compile"}).should eq(120_u8.seconds)
        Spec::ExampleTimeout.for_tags(Set{"compile", "compiles"}).should eq(120_u8.seconds)
        Spec::ExampleTimeout.for_tags(Set{"slow", "compile"}).should eq(120_u8.seconds)
        Spec::ExampleTimeout.for_tags(Set{"compile", "slow", "compiles"}).should eq(120_u8.seconds)
        Spec::ExampleTimeout.for_tags(Set{"compile", "slow", "network"}).should eq(120_u8.seconds)
      end
    end

    context "just past the boundary" do
      it "keeps the slow limit or default when the compile tag has one extra letter" do
        Spec::ExampleTimeout.for_tags(Set{"compiles"}).should eq(15_u8.seconds)
        Spec::ExampleTimeout.for_tags(Set{"slow"}).should eq(60_u8.seconds)
        Spec::ExampleTimeout.for_tags(Set{"slow", "compiles"}).should eq(60_u8.seconds)
        Spec::ExampleTimeout.for_tags(Set{"Compile"}).should_not eq(120_u8.seconds)
      end
    end
  end
end

{% unless flag?(:without_mt) %}
  describe Spec::MTAbortTimeout do
    describe ".watch" do
      context "at the boundary" do
        it "finishes a ready example without recording a timeout" do
          root = FakeRootContext.new
          definition = Spec::Example.new(root, "ready", __FILE__, __LINE__, __LINE__, false, nil, nil)
          ran = false
          worker = Spec::Example::Procsy.new(definition) { ran = true }
          Spec::MTAbortTimeout.watch(worker) do |budget|
            budget.should eq(15_u8.seconds)
            budget
          end
          ran.should be_true
          root.results_for(:fail).should be_empty
        end

        it "propagates the original exception when the example fails first" do
          root = FakeRootContext.new
          definition = Spec::Example.new(root, "error", __FILE__, __LINE__, __LINE__, false, "slow", nil)
          worker = Spec::Example::Procsy.new(definition) { raise ArgumentError.new("worker failed") }
          expect_raises(ArgumentError, /\Aworker failed\z/) do
            Spec::MTAbortTimeout.watch(worker) do |budget|
              budget.should eq(60_u8.seconds)
              budget
            end
          end
          root.results_for(:fail).should be_empty
        end
      end

      context "just past the boundary" do
        it "reports one real expiry at the example location and accepts a late return" do
          root = FakeRootContext.new
          group = Spec::ExampleGroup.new(root, "outer", __FILE__, __LINE__, __LINE__, false, "compile")
          definition = Spec::Example.new(group, "blocked", __FILE__, __LINE__, __LINE__, false, "slow", nil)
          release = Channel(Bool).new
          finished = Channel(Bool).new
          worker = Spec::Example::Procsy.new(definition) do
            release.receive?
            finished.send(true)
          end
          failures = root.results_for(:fail)
          failures.should be_empty
          begin
            Spec::MTAbortTimeout.watch(worker) do |budget|
              budget.should eq(120_u8.seconds)
              1_u8.millisecond
            end
          ensure
            release.close
          end
          failures.size.should eq(1_u8)
          failure = failures.first
          failure.description.should eq("outer blocked")
          failure.file.should eq(definition.file)
          failure.line.should eq(definition.line)
          failure.elapsed.should eq(1_u8.millisecond)
          failure.exception.should be_a(Spec::AssertionFailed)
          failure.exception.as(Spec::AssertionFailed).message.should eq("spec timed out after 00:00:00.001000000")
          finished.receive.should be_true
          failures.size.should eq(1_u8)
        end
      end
    end
  end
{% end %}
