require "/Users/sang/Projects/individual-projects/concerns_on_rails/spec/spec_helper"

describe "F hashable regenerate_<old>! after a subclass re-declares another field" do
  before do
    ActiveRecord::Schema.define do
      create_table :f_codes, force: true do |t|
        t.string :code
        t.string :ref
      end
    end
  end

  after { ActiveRecord::Base.connection.drop_table(:f_codes) }

  it "regenerate_code! rewrites :code, not the subclass's :ref" do
    parent = Class.new(TestModel) do
      self.table_name = "f_codes"
      include ConcernsOnRails::Hashable
      hashable_by :code
    end
    child = Class.new(parent) { hashable_by :ref }
    record = child.create!(code: "keep-me-code", ref: "keep-me-ref")
    record.regenerate_code!
    record.reload
    expect(record.ref).to eq("keep-me-ref")
    expect(record.code).not_to eq("keep-me-code")
  end
end
