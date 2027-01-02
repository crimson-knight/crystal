# crystal: strict
require "../../spec_helper"

private def insertion_owner : Crystal::ModuleType
  owner = semantic("class InsertionOwner\nend", filename: "insert.cr").program.types["InsertionOwner"]
  owner.as?(Crystal::ModuleType) || fail "expected a class"
end

private def overload_for_insertion(owner : Crystal::ModuleType, restriction : String) : Crystal::Def
  node = parse("def a(value : #{restriction}); end").as?(Crystal::Def) || fail "expected a method"
  node.owner = owner
  node
end

describe Crystal::DefWithMetadata do
  describe "#insertion_point" do
    it "chooses the first strict win after an incomparable peer, leaving the input alone" do
      owner = insertion_owner
      unrelated = overload_for_insertion(owner, "Float64")
      broad = overload_for_insertion(owner, "Int32 | String")
      list = [Crystal::DefWithMetadata.new(unrelated), Crystal::DefWithMetadata.new(broad)]
      narrow = Crystal::DefWithMetadata.new(overload_for_insertion(owner, "Int32"))
      narrow.insertion_point(list, owner).should eq({1_u32, false})
      list.size.should eq(2_u8)
      list.first.def.same?(unrelated).should be_true
      list.last.def.same?(broad).should be_true
      owner.lookup_defs_without_parents("a").should be_empty
    end

    context "at the boundary of a missing or incomparable peer" do
      it "chooses the first slot or the append position" do
        owner = insertion_owner
        list = [] of Crystal::DefWithMetadata
        candidate = Crystal::DefWithMetadata.new(overload_for_insertion(owner, "Float64"))
        candidate.insertion_point(list, owner).should eq({0_u32, false})
        list << Crystal::DefWithMetadata.new(overload_for_insertion(owner, "Int32"))
        candidate.insertion_point(list, owner).should eq({1_u32, false})
        list.size.should eq(1_u8)
      end
    end

    context "just past the boundary of a new signature" do
      it "returns the occupied slot and leaves replacement to the caller" do
        owner = insertion_owner
        original = overload_for_insertion(owner, "Int32")
        replacement = overload_for_insertion(owner, "Int32")
        list = [Crystal::DefWithMetadata.new(original)]
        Crystal::DefWithMetadata.new(replacement).insertion_point(list, owner).should eq({0_u32, true})
        list.first.def.same?(replacement).should be_false
        original.next.should be_nil
        replacement.previous.should be_nil
      end
    end
  end
end

describe Crystal::ModuleType do
  describe "#add_def" do
    it "inserts the stricter declaration ahead of the first match and keeps its peers" do
      owner = insertion_owner
      broad = overload_for_insertion(owner, "Int32 | String")
      other = overload_for_insertion(owner, "Float64")
      narrow = overload_for_insertion(owner, "Int32")
      owner.lookup_defs_without_parents("a").should be_empty
      owner.add_def(broad).should be_nil
      owner.lookup_defs_without_parents("a").should eq([broad])
      owner.add_def(other).should be_nil
      owner.lookup_defs_without_parents("a").should eq([broad, other])
      owner.add_def(narrow).should be_nil
      owner.lookup_defs_without_parents("a").should eq([narrow, broad, other])
      broad.next.should be_nil
      narrow.previous.should be_nil
    end

    context "at the boundary of an equivalent signature" do
      it "preserves the previous definition, links and inherited documentation" do
        owner = insertion_owner
        original = overload_for_insertion(owner, "Int32")
        original.doc = "Original"
        replacement = overload_for_insertion(owner, "Int32")
        owner.add_def(original).should be_nil
        original.next.should be_nil
        replacement.previous.should be_nil
        owner.add_def(replacement).try(&.same?(original)).should be_true
        owner.lookup_defs_without_parents("a").size.should eq(1_u8)
        owner.lookup_defs_without_parents("a").first.same?(replacement).should be_true
        replacement.previous.try(&.def.same?(original)).should be_true
        original.next.try(&.same?(replacement)).should be_true
        replacement.doc.should eq("Original")
        newer = overload_for_insertion(owner, "Int32")
        newer.doc = "New"
        owner.add_def(newer).try(&.same?(replacement)).should be_true
        newer.doc.should eq("New")
        replacement.next.try(&.same?(newer)).should be_true
        replacement.previous.try(&.def.same?(original)).should be_true
        original.next.try(&.same?(replacement)).should be_true
      end
    end

    context "just past the boundary of an equivalent signature" do
      it "keeps both definitions when the new signature is less specific" do
        owner = insertion_owner
        first = overload_for_insertion(owner, "String")
        other = overload_for_insertion(owner, "Int32 | String")
        owner.add_def(first).should be_nil
        owner.add_def(other).should be_nil
        owner.lookup_defs_without_parents("a").should eq([first, other])
        first.next.should be_nil
        other.previous.should be_nil
      end
    end
  end
end
