require "/Users/sang/Projects/individual-projects/concerns_on_rails/spec/spec_helper"

describe "F searchable interior NUL" do
  before do
    ActiveRecord::Schema.define do
      create_table :f_posts, force: true do |t|
        t.string :title
      end
    end
  end

  after { ActiveRecord::Base.connection.drop_table(:f_posts) }

  let(:klass) do
    Class.new(TestModel) do
      self.table_name = "f_posts"
      include ConcernsOnRails::Searchable
      searchable_by :title
    end
  end

  it "treats a query with an interior NUL (?q=a%00b) as matching nothing, not a 500" do
    klass.create!(title: "ab")
    expect(klass.search("a\u0000b").to_a).to eq([])
  end

  it "does not raise for ranked search either" do
    klass.create!(title: "ab")
    expect(klass.search("a\u0000b", ranked: true).to_a).to eq([])
  end
end
