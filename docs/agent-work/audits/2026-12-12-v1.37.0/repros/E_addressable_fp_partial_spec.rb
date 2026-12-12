require "/Users/sang/Projects/individual-projects/concerns_on_rails/spec/spec_helper"

describe "Addressable fingerprint: on a partial select" do
  before do
    ActiveRecord::Schema.define do
      create_table :e_fp_locations, force: true do |t|
        t.string :name
        t.string :line1
        t.string :city
        t.string :postal_code
        t.string :country
        t.string :fp
      end
    end
  end

  after { ActiveRecord::Base.connection.drop_table(:e_fp_locations, if_exists: true) }

  let(:klass) do
    Class.new(TestModel) do
      self.table_name = "e_fp_locations"
      include ConcernsOnRails::Models::Addressable
      addressable_by fingerprint: :fp
    end
  end

  it "saving a non-address column of a record loaded without the address columns does not raise" do
    rec = klass.create!(name: "a", line1: "1 Main St", city: "Ottawa", postal_code: "K1A 0B1", country: "CA")
    partial = klass.select(:id, :name).find(rec.id)
    expect { partial.update_attribute(:name, "b") }.not_to raise_error
    expect(klass.find(rec.id).fp).to eq(rec.fp)
  end

  it "mirrors the documented 'skips a column a partial select did not load' spec with fingerprint: on" do
    rec = klass.create!(line1: "1 Main St", city: "Ottawa", postal_code: "K1A 0B1", country: "CA")
    partial = klass.select(:id, :postal_code).find(rec.id)
    expect { partial.update_attribute(:postal_code, " k2p  1l4 ") }.not_to raise_error
  end
end
