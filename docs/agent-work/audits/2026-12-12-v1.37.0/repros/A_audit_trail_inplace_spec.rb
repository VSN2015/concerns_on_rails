require "/Users/sang/Projects/individual-projects/concerns_on_rails/spec/spec_helper"

describe "Auditable audit_trail memo (slice A)" do
  before do
    ActiveRecord::Schema.define do
      create_table :a_trail_rows, force: true do |t|
        t.integer :price
        t.text :audit_log
      end
    end
  end

  after { ActiveRecord::Base.connection.drop_table(:a_trail_rows) }

  it "A-1 audit_trail is not answered stale after an in-place edit of the audit column" do
    klass = Class.new(TestModel) do
      self.table_name = "a_trail_rows"
      include ConcernsOnRails::Models::Auditable
      auditable_by :price
    end
    rec = klass.create!(price: 1).reload
    expect(rec.audit_trail.size).to eq(1)

    rec.audit_log.replace("[]") # in-place; Rails' String type sees it as a change and saves it
    rec.save!

    expect(klass.find(rec.id).audit_trail).to eq([]) # what is stored
    expect(rec.audit_trail).to eq([])                 # memo keyed by the SAME (mutated) String object
  end
end
