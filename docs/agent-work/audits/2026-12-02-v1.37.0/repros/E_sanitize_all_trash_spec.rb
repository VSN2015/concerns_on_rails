require "/Users/sang/Projects/individual-projects/concerns_on_rails/spec/spec_helper"

RSpec.describe "E: Sanitizable.sanitize_all! skips SoftDeletable-hidden rows" do
  before do
    ActiveRecord::Schema.define do
      create_table :e_san_articles, force: true do |t|
        t.text :body
        t.datetime :deleted_at
      end
    end
  end
  after { ActiveRecord::Base.connection.drop_table(:e_san_articles, if_exists: true) }

  let(:model) do
    Class.new(TestModel) do
      self.table_name = "e_san_articles"
      include ConcernsOnRails::Models::SoftDeletable
      include ConcernsOnRails::Models::Sanitizable
      sanitizable :body, on: :write
    end
  end

  it "repairs a trashed row's raw markup, so restore! does not resurrect it" do
    rec = model.create!(body: "hi")
    rec.update_column(:body, "<script>alert(1)</script>hi")
    rec.soft_delete!
    model.sanitize_all!
    rec = model.unscoped.find(rec.id)
    rec.restore!
    expect(model.find(rec.id).body).to eq("alert(1)hi")
  end
end
