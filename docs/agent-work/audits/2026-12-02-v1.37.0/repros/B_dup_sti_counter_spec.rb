require "/Users/sang/Projects/individual-projects/concerns_on_rails/spec/spec_helper"

RSpec.describe "B: Duplicable keeps a counter declared on a child STI subclass" do
  before do
    ActiveRecord::Schema.define do
      create_table :bdc_posts, force: true do |t|
        t.string :title
        t.integer :approved_count, default: 0, null: false
      end
      create_table :bdc_comments, force: true do |t|
        t.string :type
        t.integer :bdc_post_id
      end
    end
    stub_const("BdcComment", Class.new(TestModel) do
      self.table_name = "bdc_comments"
      belongs_to :bdc_post, class_name: "BdcPost", optional: true
    end)
    stub_const("BdcApprovedComment", Class.new(BdcComment) do
      include ConcernsOnRails::Models::CounterCacheable
      counter_cacheable_by :bdc_post, count: :approved_count
    end)
    stub_const("BdcPost", Class.new(TestModel) do
      self.table_name = "bdc_posts"
      include ConcernsOnRails::Models::Duplicable
      has_many :bdc_comments, class_name: "BdcComment", foreign_key: :bdc_post_id
      duplicable_by associations: [:bdc_comments]
    end)
  end

  after do
    %i[bdc_posts bdc_comments].each { |t| ActiveRecord::Base.connection.drop_table(t, if_exists: true) }
  end

  it "counts the copied subclass children once" do
    post = BdcPost.create!(title: "a")
    2.times { BdcApprovedComment.create!(bdc_post: post) }
    expect(post.reload.approved_count).to eq(2)

    copy = BdcPost.find(post.id).duplicate!
    expect(copy.bdc_comments.reload.count).to eq(2)
    expect(BdcPost.find(copy.id).approved_count).to eq(2)
  end
end
