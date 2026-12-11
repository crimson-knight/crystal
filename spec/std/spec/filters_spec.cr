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

      context "at the boundary: quotient 1" do
        it "keeps every example in the one slice" do
          root = build_spec("f.cr")
          root.run_filters(split_filter: Spec::SplitFilter.new(remainder: 0, quotient: 1))
          all_spec_descriptions(root).should eq all_spec_descriptions(build_spec("f.cr"))
        end
      end

      context "at the boundary: the last remainder, quotient - 1" do
        it "keeps the last example of each quotient" do
          root = build_spec("f.cr")
          root.run_filters(split_filter: Spec::SplitFilter.new(remainder: 3, quotient: 4))
          all_spec_descriptions(root).should eq %w[root context_f_2 example_f_2_2]
        end
      end

      context "at the boundary: an empty suite" do
        it "keeps nothing and raises nothing" do
          root = build_spec("f.cr", count: 0)
          root.run_filters(split_filter: Spec::SplitFilter.new(remainder: 0, quotient: 4))
          all_spec_descriptions(root).should eq %w[root]
        end
      end

      context "just past the boundary: remainder equal to quotient" do
        it "raises ArgumentError instead of keeping no example" do
          root = build_spec("f.cr")
          expect_raises(ArgumentError, "Split must be REMAINDER%QUOTIENT with QUOTIENT at least 1 and REMAINDER from 0 to QUOTIENT - 1, got 4%4") do
            root.run_filters(split_filter: Spec::SplitFilter.new(remainder: 4, quotient: 4))
          end
        end
      end

      context "just past the boundary: a negative remainder" do
        it "raises ArgumentError" do
          root = build_spec("f.cr")
          expect_raises(ArgumentError, "got -1%4") do
            root.run_filters(split_filter: Spec::SplitFilter.new(remainder: -1, quotient: 4))
          end
        end
      end

      context "just past the boundary: quotient 0" do
        it "raises ArgumentError instead of DivisionByZeroError" do
          root = build_spec("f.cr")
          expect_raises(ArgumentError, "got 0%0") do
            root.run_filters(split_filter: Spec::SplitFilter.new(remainder: 0, quotient: 0))
          end
        end
      end
    end
  end
end

describe Spec::CLI do
  describe "#split_randomize_and_filter_examples" do
    it "gives every example to exactly one slice when each slice has its own seed" do
      quotient = 4
      list_of_all_examples = example_descriptions(build_spec("f.cr", count: 25))

      list_of_examples_run = (0...quotient).flat_map do |remainder|
        cli = Spec::CLI.new
        build_spec("f.cr", root: cli.root_context, count: 25)
        cli.order = 1000_u64 + remainder
        cli.add_split_filter("#{remainder}%#{quotient}")
        cli.split_randomize_and_filter_examples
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
        cli.split_randomize_and_filter_examples
        example_descriptions(cli.root_context)
      end

      list_of_slices[0].should_not eq list_of_slices[1]
      list_of_slices[0].sort.should eq list_of_slices[1].sort
    end

    it "orders a filtered run without a split as the full run with the same seed" do
      list_of_filters = [
        %w[-e example_f_1],
        %w[-e _2],
        %w[--tag slow],
      ]
      list_of_filters.each do |filter_arguments|
        # The order every earlier release gave: the whole suite shuffled, then filtered.
        full_run_cli = Spec::CLI.new
        build_tagged_spec(full_run_cli.root_context)
        full_run_cli.option_parser.parse(%w[--order 4242] + filter_arguments)
        full_run_cli.maybe_randomize
        full_run_cli.run_filters_other_than_split

        filtered_run_cli = Spec::CLI.new
        build_tagged_spec(filtered_run_cli.root_context)
        filtered_run_cli.option_parser.parse(%w[--order 4242] + filter_arguments)
        filtered_run_cli.split_randomize_and_filter_examples

        list_of_examples = example_descriptions(filtered_run_cli.root_context)
        list_of_examples.size.should be > 1
        list_of_examples.should eq example_descriptions(full_run_cli.root_context)
      end
    end
  end

  describe "#add_split_filter" do
    it "accepts the first and last slice of a quotient" do
      cli = Spec::CLI.new
      cli.add_split_filter("0%4")
      cli.add_split_filter("3%4")
      cli.add_split_filter("0%1")
    end

    it "refuses quotient 0" do
      expect_raises(ArgumentError, "Split must be REMAINDER%QUOTIENT with QUOTIENT at least 1 and REMAINDER from 0 to QUOTIENT - 1, got 0%0") do
        Spec::CLI.new.add_split_filter("0%0")
      end
    end

    it "refuses a remainder equal to the quotient" do
      expect_raises(ArgumentError, "got 4%4") do
        Spec::CLI.new.add_split_filter("4%4")
      end
    end

    it "refuses text that is not REMAINDER%QUOTIENT" do
      expect_raises(ArgumentError, %(Split must be REMAINDER%QUOTIENT, got "half")) do
        Spec::CLI.new.add_split_filter("half")
      end
    end
  end
end

# Twenty contexts of two examples each; the first example of every third
# context is tagged "slow".
private def build_tagged_spec(root : Spec::RootContext) : Nil
  build_spec("f.cr", root: root, count: 20)
  root.children.each_with_index do |context, index|
    next unless index % 3 == 0
    first_example = context.as(Spec::ExampleGroup).children[0].as(Spec::Example)
    first_example.tags = Set{"slow"}
  end
end

private def example_descriptions(root : Spec::Context) : Array(String)
  list_of_descriptions = root.children.flat_map { |child| all_spec_descriptions(child) }
  list_of_descriptions.select(&.starts_with?("example_"))
end
