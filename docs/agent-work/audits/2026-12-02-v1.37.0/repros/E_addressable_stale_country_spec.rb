require "/Users/sang/Projects/individual-projects/concerns_on_rails/spec/spec_helper"

RSpec.describe "E: Addressable re-validation keeps a postal normalized for the OLD country" do
  before do
    ActiveRecord::Schema.define do
      create_table :e_addr_places, force: true do |t|
        t.string :line1
        t.string :city
        t.string :postal_code
        t.string :country
      end
    end
  end
  after { ActiveRecord::Base.connection.drop_table(:e_addr_places, if_exists: true) }

  let(:model) do
    Class.new(TestModel) do
      self.table_name = "e_addr_places"
      include ConcernsOnRails::Models::Addressable
      addressable_by
    end
  end

  it "normalizes the postal code for the country it is saved with" do
    fresh = model.new(line1: "1 A St", city: "Ottawa", postal_code: "k1a0b1", country: "CA")
    fresh.save!
    expect(fresh.postal_code).to eq("K1A 0B1")

    corrected = model.new(line1: "1 A St", city: "Ottawa", postal_code: "k1a0b1", country: "US")
    corrected.valid? # US form rejected; user fixes the country
    corrected.country = "CA"
    corrected.save!
    expect(corrected.postal_code).to eq(fresh.postal_code)
  end
end
