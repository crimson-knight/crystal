require "./spec_helper"

module Spec::Item
  setter focus : Bool
  setter tags : Set(String)?
end

describe Spec::RootContext do
  describe "#run_filters" do
    describe "by pattern" do
      it "on an example" do
        root = build_spec("f.cr")
        root.run_filters(pattern: /example_f_2_2/)
        all_spec_descriptions(root).should eq %w[root context_f_2 example_f_2_2]
      end

      it "on a context" do
        root = build_spec("f.cr")
        root.run_filters(pattern: /context_f_2/)
        all_spec_descriptions(root).should eq %w[root context_f_2 example_f_2_1 example_f_2_2]
      end
    end

    describe "by line" do
      it "on a context's start line'" do
        root = build_spec("f.cr")
        root.run_filters(line: 11)
        all_spec_descriptions(root).should eq %w[root context_f_2 example_f_2_1 example_f_2_2]
      end

      it "between examples" do
        root = build_spec("f.cr")
        root.run_filters(line: 15)
        all_spec_descriptions(root).should eq %w[root context_f_2 example_f_2_1 example_f_2_2]
      end

      it "on an example's start line" do
        root = build_spec("f.cr")
        root.run_filters(line: 16)
        all_spec_descriptions(root).should eq %w[root context_f_2 example_f_2_2]
      end

      it "in an example" do
        root = build_spec("f.cr")
        root.run_filters(line: 17)
        all_spec_descriptions(root).should eq %w[root context_f_2 example_f_2_2]
      end

      it "on an example's end line" do
        root = build_spec("f.cr")
        root.run_filters(line: 18)
        all_spec_descriptions(root).should eq %w[root context_f_2 example_f_2_2]
      end

      it "on a context's end line'" do
        root = build_spec("f.cr")
        root.run_filters(line: 19)
        all_spec_descriptions(root).should eq %w[root context_f_2 example_f_2_1 example_f_2_2]
      end
    end

    describe "by locations" do
      it "on a context's start line'" do
        root = build_spec("f.cr")
        root.run_filters(locations: {"f.cr" => [11]})
        all_spec_descriptions(root).should eq %w[root context_f_2 example_f_2_1 example_f_2_2]
      end

      it "between examples" do
        root = build_spec("f.cr")
        root.run_filters(locations: {"f.cr" => [15]})
        all_spec_descriptions(root).should eq %w[root context_f_2 example_f_2_1 example_f_2_2]
      end

      it "on an example's start line" do
        root = build_spec("f.cr")
        root.run_filters(locations: {"f.cr" => [16]})
        all_spec_descriptions(root).should eq %w[root context_f_2 example_f_2_2]
      end

      it "in an example" do
        root = build_spec("f.cr")
        root.run_filters(locations: {"f.cr" => [17]})
        all_spec_descriptions(root).should eq %w[root context_f_2 example_f_2_2]
      end

      it "on an example's end line" do
        root = build_spec("f.cr")
        root.run_filters(locations: {"f.cr" => [18]})
        all_spec_descriptions(root).should eq %w[root context_f_2 example_f_2_2]
      end

      it "on a context's end line'" do
        root = build_spec("f.cr")
        root.run_filters(locations: {"f.cr" => [19]})
        all_spec_descriptions(root).should eq %w[root context_f_2 example_f_2_1 example_f_2_2]
      end
    end

    describe "by focus" do
      it "on an example" do
        root = build_spec("f.cr")
        root.children[1].as(Spec::ExampleGroup).children[1].as(Spec::Example).focus = true
        root.run_filters(focus: true)
        all_spec_descriptions(root).should eq %w[root context_f_2 example_f_2_2]
      end

      it "on a context" do
        root = build_spec("f.cr")
        root.children[1].as(Spec::ExampleGroup).focus = true
        root.run_filters(focus: true)
        all_spec_descriptions(root).should eq %w[root context_f_2 example_f_2_1 example_f_2_2]
      end
    end

    describe "by tags" do
      it "on an example" do
        root = build_spec("f.cr")
        root.children[1].as(Spec::ExampleGroup).children[1].as(Spec::Example).tags = Set{"fast"}
        root.run_filters(tags: Set{"fast"})
        all_spec_descriptions(root).should eq %w[root context_f_2 example_f_2_2]
      end

      it "on a context" do
        root = build_spec("f.cr")
        root.children[1].as(Spec::ExampleGroup).tags = Set{"fast"}
        root.run_filters(tags: Set{"fast"})
        all_spec_descriptions(root).should eq %w[root context_f_2 example_f_2_1 example_f_2_2]
      end
    end

    describe "by anti_tags" do
      it "on an example" do
        root = build_spec("f.cr")
        root.children[0].as(Spec::ExampleGroup).children[0].as(Spec::Example).tags = Set{"slow"}
        root.children[0].as(Spec::ExampleGroup).children[1].as(Spec::Example).tags = Set{"slow"}
        root.run_filters(anti_tags: Set{"slow"})
        all_spec_descriptions(root).should eq %w[root context_f_2 example_f_2_1 example_f_2_2]
      end

      it "on a context" do
        root = build_spec("f.cr")
        root.children[0].as(Spec::ExampleGroup).tags = Set{"slow"}
        root.run_filters(anti_tags: Set{"slow"})
        all_spec_descriptions(root).should eq %w[root context_f_2 example_f_2_1 example_f_2_2]
      end
    end

    describe "by split" do
      it "keeps every quotient-th example in definition order" do
        root = build_spec("f.cr")
        root.run_filters(split_filter: Spec::SplitFilter.new(remainder: 1, quotient: 2))
        all_spec_descriptions(root).should eq %w[root context_f_1 example_f_1_2 context_f_2 example_f_2_2]
      end

      it "counts from the first example on every run" do
        first_root = build_spec("f.cr")
        first_root.run_filters(split_filter: Spec::SplitFilter.new(remainder: 0, quotient: 3))
        second_root = build_spec("f.cr")
        second_root.run_filters(split_filter: Spec::SplitFilter.new(remainder: 0, quotient: 3))

        all_spec_descriptions(first_root).should eq %w[root context_f_1 example_f_1_1 context_f_2 example_f_2_2]
        all_spec_descriptions(second_root).should eq all_spec_descriptions(first_root)
      end
    end
  end
end

describe Spec::CLI do
  describe "#filter_then_randomize_examples" do
    it "gives every example to exactly one slice when each slice has its own seed" do
      quotient = 4
      list_of_all_examples = example_descriptions(build_spec("f.cr", count: 25))

      list_of_examples_run = (0...quotient).flat_map do |remainder|
        cli = Spec::CLI.new
        build_spec("f.cr", root: cli.root_context, count: 25)
        cli.order = 1000_u64 + remainder
        cli.add_split_filter("#{remainder}%#{quotient}")
        cli.filter_then_randomize_examples
        example_descriptions(cli.root_context)
      end

      list_of_examples_run.size.should eq list_of_all_examples.size
      list_of_examples_run.sort.should eq list_of_all_examples.sort
    end

    it "keeps the same examples in a slice whatever the seed" do
      list_of_slices = [11_u64, 22_u64].map do |seed|
        cli = Spec::CLI.new
        build_spec("f.cr", root: cli.root_context, count: 25)
        cli.order = seed
        cli.add_split_filter("1%4")
        cli.filter_then_randomize_examples
        example_descriptions(cli.root_context)
      end

      list_of_slices[0].should_not eq list_of_slices[1]
      list_of_slices[0].sort.should eq list_of_slices[1].sort
    end
  end
end

private def example_descriptions(root : Spec::Context) : Array(String)
  list_of_descriptions = root.children.flat_map { |child| all_spec_descriptions(child) }
  list_of_descriptions.select(&.starts_with?("example_"))
end
