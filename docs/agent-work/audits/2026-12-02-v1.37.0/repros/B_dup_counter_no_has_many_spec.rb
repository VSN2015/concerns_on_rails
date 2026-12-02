require "/Users/sang/Projects/individual-projects/concerns_on_rails/spec/spec_helper"

RSpec.describe "B: Duplicable keeps a CounterCacheable counter when the parent declares no has_many" do
  before do
    ActiveRecord::Schema.define do
      create_table :bdn_posts, force: true do |t|
        t.string :title
        t.integer :bdn_comments_count, default: 0, null: false
      end
      create_table :bdn_comments, force: true do |t|
        t.integer :bdn_post_id
      end
    end
    stub_const("BdnPost", Class.new(TestModel) do
      self.table_name = "bdn_posts"
      include ConcernsOnRails::Models::Duplicable
    end)
    stub_const("BdnComment", Class.new(TestModel) do
      self.table_name = "bdn_comments"
      include ConcernsOnRails::Models::CounterCacheable
      belongs_to :bdn_post, class_name: "BdnPost", optional: true
      counter_cacheable_by :bdn_post
    end)
  end

  after do
    %i[bdn_posts bdn_comments].each { |t| ActiveRecord::Base.connection.drop_table(t, if_exists: true) }
  end

  it "does not hand the copy the original's child count" do
    post = BdnPost.create!(title: "a")
    3.times { BdnComment.create!(bdn_post: post) }
    copy = post.reload.duplicate!
    expect(BdnComment.where(bdn_post_id: copy.id).count).to eq(0)
    expect(copy.reload.bdn_comments_count).to eq(0)
  end
end
