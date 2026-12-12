require "/Users/sang/Projects/individual-projects/concerns_on_rails/spec/spec_helper"

describe "C Duplicable has_many child trashed only in memory" do
  before do
    ActiveRecord::Schema.define do
      create_table :c_inv, force: true do |t|
        t.string :title
      end
      create_table :c_lines, force: true do |t|
        t.integer :c_inv_id
        t.string :body
        t.datetime :deleted_at
      end
    end
    stub_const("CLine", Class.new(TestModel) do
      self.table_name = "c_lines"
      include ConcernsOnRails::SoftDeletable
    end)
    stub_const("CInv", Class.new(TestModel) do
      self.table_name = "c_inv"
      include ConcernsOnRails::Models::Duplicable
      has_many :c_lines, class_name: "CLine", foreign_key: :c_inv_id
      has_one :c_line, class_name: "CLine", foreign_key: :c_inv_id
      duplicable_by associations: %i[c_lines]
    end)
  end

  after do
    ActiveRecord::Base.connection.drop_table(:c_inv)
    ActiveRecord::Base.connection.drop_table(:c_lines)
  end

  # The has_one form copies the stored (live) row (duplicable_spec:199): live vs
  # trashed is the SAVED stamp. The has_many form drops the child entirely.
  it "copies a loaded has_many child whose stamp is set only in memory (row still live)" do
    inv = CInv.create!(title: "A")
    CLine.create!(c_inv_id: inv.id, body: "stored")
    inv.c_lines.load
    inv.c_lines.first.deleted_at = Time.zone.now # unsaved

    copy = inv.duplicate!
    expect(CLine.where(c_inv_id: copy.id).count).to eq(1)
  end
end
