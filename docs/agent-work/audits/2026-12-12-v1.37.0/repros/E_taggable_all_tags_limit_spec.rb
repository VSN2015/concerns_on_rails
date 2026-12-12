require "/Users/sang/Projects/individual-projects/concerns_on_rails/spec/spec_helper"

describe "Taggable all_tags on a limited/ordered relation" do
  before do
    ActiveRecord::Schema.define do
      create_table :e_tag_rows, force: true do |t|
        t.string :tags
      end
    end
  end

  after { ActiveRecord::Base.connection.drop_table(:e_tag_rows, if_exists: true) }

  let(:klass) do
    Class.new(TestModel) do
      self.table_name = "e_tag_rows"
      include ConcernsOnRails::Models::Taggable
      taggable_by :tags
    end
  end

  it "lists the tags of the rows the relation's ORDER + LIMIT select, like tag_counts does" do
    klass.create!(tag_list: "old")
    klass.create!(tag_list: "mid")
    klass.create!(tag_list: "new")

    newest = klass.order(id: :desc).limit(1)
    expect(newest.tag_counts.keys).to eq(["new"]) # the sibling honours the window
    expect(newest.all_tags).to eq(["new"])
  end
end
