# crystal: strict

require "spec"
require "../../support/example_timeout"

describe Spec::ExampleTimeout do
  it "keeps the ordinary limit for absent and unrelated tags" do
    Spec::ExampleTimeout.for_tags(Set(String).new).should eq(15_u8.seconds)
    Spec::ExampleTimeout.for_tags(Set{"compiles"}).should eq(15_u8.seconds)
  end

  it "keeps the slow limit until the example also builds a program" do
    Spec::ExampleTimeout.for_tags(Set{"slow"}).should eq(60_u8.seconds)
    Spec::ExampleTimeout.for_tags(Set{"slow", "compiles"}).should eq(60_u8.seconds)
    Spec::ExampleTimeout.for_tags(Set{"slow", "compile"}).should eq(120_u8.seconds)
  end

  it "gives one compile allowance even with multiple tags" do
    Spec::ExampleTimeout.for_tags(Set{"compile"}).should eq(120_u8.seconds)
    Spec::ExampleTimeout.for_tags(Set{"compile", "slow", "network"}).should eq(120_u8.seconds)
  end
end
