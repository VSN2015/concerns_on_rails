require "/Users/sang/Projects/individual-projects/concerns_on_rails/spec/spec_helper"

# B-1: a purge rolled back by the batch's failure is put back (not destroyed, not frozen) by
# HookedWrite.restoring, but ActiveRecord's @_trigger_destroy_callback (set by `destroy`, only
# reset on a FULL rollback or a commit) is left set, so the restored record's NEXT commit — an
# ordinary update — runs its after_destroy_commit / after_commit(on: :destroy) callbacks.
describe "B-1 restored purge fires after_destroy_commit on a later update" do
  before do
    ActiveRecord::Schema.define do
      create_table :br_posts, force: true do |t|
        t.string :title
        t.datetime :deleted_at
        t.timestamps
      end
      create_table :br_comments, force: true do |t|
        t.integer :br_post_id
        t.string :body
        t.datetime :deleted_at
        t.timestamps
      end
    end
    comment = Class.new(TestModel) do
      self.table_name = "br_comments"
      include ConcernsOnRails::Models::SoftDeletable
      validates :body, presence: true
      class_attribute :log, default: []
      after_destroy_commit { self.class.log += [[:destroy_commit, id]] }
    end
    stub_const("BrComment", comment)
    post = Class.new(TestModel) do
      self.table_name = "br_posts"
      has_many :all_comments, -> { with_deleted }, class_name: "BrComment", foreign_key: :br_post_id
    end
    stub_const("BrPost", post)
  end

  after do
    ActiveRecord::Base.connection.drop_table(:br_posts)
    ActiveRecord::Base.connection.drop_table(:br_comments)
  end

  it "association destroy_all (no caller transaction)" do
    post = BrPost.create!(title: "p")
    trashed = BrComment.create!(br_post_id: post.id, body: "old")
    trashed.soft_delete!
    live = BrComment.create!(br_post_id: post.id, body: "x")
    BrComment.where(id: live.id).update_all(body: "") # this live row can't be soft-deleted (invalid)

    comments = post.all_comments.load
    expect { post.all_comments.destroy_all }.to raise_error(ActiveRecord::RecordNotSaved)

    instance = comments.find { |c| c.id == trashed.id }
    expect(instance).not_to be_destroyed
    expect(BrComment.unscoped.exists?(trashed.id)).to be(true)

    instance.update!(body: "edited")
    expect(BrComment.log).to eq([]) # got [[:destroy_commit, id]]: a destroy callback for a live, merely updated row
  end

  it "loaded relation destroy_all inside a caller transaction" do
    trashed = BrComment.create!(body: "old")
    trashed.soft_delete!
    live = BrComment.create!(body: "x")
    BrComment.where(id: live.id).update_all(body: "")

    rel = nil
    BrComment.transaction do
      rel = BrComment.with_deleted.order(:id).load
      begin
        rel.destroy_all
      rescue ActiveRecord::RecordNotSaved
        nil
      end
    end
    instance = rel.to_a.find { |c| c.id == trashed.id }
    expect(instance).not_to be_destroyed

    instance.update!(body: "edited")
    expect(BrComment.log).to eq([])
  end
end
