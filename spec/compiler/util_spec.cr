require "spec"
require "compiler/crystal/util"

describe Crystal do
  describe ".relative_filename" do
    it "shortens a file under the working directory" do
      path = File.join("cache", "validator.o")
      Crystal.relative_filename(File.join(Dir.current, path)).should eq(path)
    end

    context "at the boundary" do
      it "preserves the existing empty suffix for the directory itself" do
        Crystal.relative_filename(Dir.current).should eq("")
      end
    end

    context "just past the boundary" do
      it "leaves a sibling with one additional character absolute" do
        sibling = File.join("#{Dir.current}x", "unit.o")
        Crystal.relative_filename(sibling).should eq(sibling)
        Crystal.relative_filename(sibling).should_not eq(File.join("x", "unit.o"))
      end

      it "keeps an absent filename absent" do
        Crystal.relative_filename(nil).should be_nil
      end
    end
  end

  describe "normalize_path" do
    sep = {{ flag?(:win32) ? "\\" : "/" }}

    it { Crystal.normalize_path("a").should eq ".#{sep}a" }
    it { Crystal.normalize_path("./a/b").should eq ".#{sep}a#{sep}b" }
    it { Crystal.normalize_path("../a/b").should eq ".#{sep}..#{sep}a#{sep}b" }
    it { Crystal.normalize_path("/foo/bar").should eq "#{sep}foo#{sep}bar" }

    {% if flag?(:win32) %}
      it { Crystal.normalize_path("C:\\foo\\bar").should eq "C:\\foo\\bar" }
      it { Crystal.normalize_path("C:foo\\bar").should eq "C:foo\\bar" }
      it { Crystal.normalize_path("\\foo\\bar").should eq "\\foo\\bar" }
      it { Crystal.normalize_path("foo\\bar").should eq ".\\foo\\bar" }
    {% end %}
  end
end
