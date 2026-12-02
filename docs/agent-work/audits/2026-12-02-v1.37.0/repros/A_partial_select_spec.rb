require "/Users/sang/Projects/individual-projects/concerns_on_rails/spec/spec_helper"

describe "A partial select (slice A)" do
  before do
    ConcernsOnRails.encryption.key = "slice-a-partial-select-key"
    ActiveRecord::Schema.define do
      create_table :a_partial_rows, force: true do |t|
        t.integer :price
        t.string :name
        t.text :audit_log
        t.text :email
        t.text :email_bidx
      end
    end
  end

  after do
    ConcernsOnRails.encryption.key = nil
    ActiveRecord::Base.connection.drop_table(:a_partial_rows)
  end

  it "A-1 Auditable keeps the stored trail when the record was loaded without the audit column" do
    klass = Class.new(TestModel) do
      self.table_name = "a_partial_rows"
      include ConcernsOnRails::Models::Auditable
      auditable_by :price
    end
    rec = klass.create!(price: 1)
    rec.update!(price: 2)
    expect(rec.reload.audit_trail.size).to eq(2)

    partial = klass.select(:id, :price).find(rec.id)
    partial.update!(price: 3)

    expect(klass.find(rec.id).audit_trail.map { |e| e["to"] }).to eq([1, 2, 3])
  end

  it "A-2 Encryptable blind index: saving a record loaded without the index column does not raise" do
    klass = Class.new(TestModel) do
      self.table_name = "a_partial_rows"
      include ConcernsOnRails::Models::Encryptable
      encryptable :email, blind_index: true
    end
    rec = klass.create!(email: "a@b.com", name: "x")
    partial = klass.select(:id, :email).find(rec.id)
    expect { partial.update!(email: "c@d.com") }.not_to raise_error
    expect(klass.find_by_email("c@d.com")&.id).to eq(rec.id)
  end
end
