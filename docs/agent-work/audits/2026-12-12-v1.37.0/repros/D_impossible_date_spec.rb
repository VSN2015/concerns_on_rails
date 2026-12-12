require "/Users/sang/Projects/individual-projects/concerns_on_rails/spec/spec_helper"

# D-1: TimeValue.cast_argument! accepts an impossible calendar date on a
# datetime column: Time.zone.parse rolls "2026-02-30" over to 2026-03-02,
# so the verb silently writes a different day (a `date` column refuses it).
describe "D-1 impossible calendar date passed to a write verb" do
  before do
    ActiveRecord::Schema.define do
      create_table :d_dates, force: true do |t|
        t.datetime :expires_at
        t.date :expires_on
        t.datetime :starts_at
        t.datetime :ends_at
        t.timestamps
      end
    end
  end
  after { ActiveRecord::Base.connection.drop_table(:d_dates) }

  let(:expiring) do
    Class.new(TestModel) do
      self.table_name = "d_dates"
      include ConcernsOnRails::Models::Expirable
      expirable_by
    end
  end

  it "a date column already refuses it (the intended contract)" do
    klass = Class.new(TestModel) do
      self.table_name = "d_dates"
      include ConcernsOnRails::Models::Expirable
      expirable_by :expires_on
    end
    expect { klass.create!.expire!("2026-02-30") }.to raise_error(ArgumentError)
  end

  it "expire! on a datetime column refuses 2026-02-30 instead of writing 2026-03-02" do
    record = expiring.create!
    expect { record.expire!("2026-02-30") }.to raise_error(ArgumentError)
    expect(record.reload.expires_at).to be_nil
  end

  it "Schedulable start! refuses 2026-06-31 instead of writing 2026-07-01" do
    klass = Class.new(TestModel) do
      self.table_name = "d_dates"
      include ConcernsOnRails::Models::Schedulable
      schedulable_by
    end
    record = klass.create!
    expect { record.start!("2026-06-31 10:00") }.to raise_error(ArgumentError)
  end
end
