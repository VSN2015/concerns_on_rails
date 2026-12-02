require "/Users/sang/Projects/individual-projects/concerns_on_rails/spec/spec_helper"

describe "review round 1" do
  before do
    ActiveRecord::Schema.define do
      create_table :rv_rows, force: true do |t|
        t.string :type
        t.integer :price
        t.string :name
        t.text :audit_log
        t.string :token
        t.string :ref
        t.datetime :expires_at
      end
      add_index :rv_rows, :name, unique: true
    end
  end
  after { ActiveRecord::Base.connection.drop_table(:rv_rows) }

  def auditable_class(&blk)
    Class.new(TestModel) do
      self.table_name = "rv_rows"
      self.inheritance_column = :_none
      include ConcernsOnRails::Models::Auditable
      auditable_by :price
      class_eval(&blk) if blk
    end
  end

  it "AUD retry after a failed write on a partial-select record keeps the trail" do
    klass = auditable_class
    klass.create!(price: 0, name: "taken")
    rec = klass.create!(price: 1, name: "mine")
    rec.update!(price: 2)
    partial = klass.select(:id, :price, :name).find(rec.id)
    partial.price = 3
    partial.name = "taken"
    expect { partial.save! }.to raise_error(ActiveRecord::RecordNotUnique)
    partial.name = "mine2"
    partial.save!
    expect(klass.find(rec.id).audit_trail.map { |e| e["to"] }).to eq([1, 2, 3])
  end

  it "AUD second save on the same partial instance keeps the trail" do
    klass = auditable_class
    rec = klass.create!(price: 1)
    partial = klass.select(:id, :price).find(rec.id)
    partial.update!(price: 2)
    partial.update!(price: 3)
    expect(klass.find(rec.id).audit_trail.map { |e| e["to"] }).to eq([1, 2, 3])
  end

  it "AUD serialized (native) audit column read from the row" do
    klass = auditable_class { serialize :audit_log, coder: JSON } rescue auditable_class { serialize :audit_log, JSON }
    rec = klass.create!(price: 1)
    klass.select(:id, :price).find(rec.id).update!(price: 2)
    expect(klass.find(rec.id).audit_trail.map { |e| e["to"] }).to eq([1, 2])
  end

  it "AUD STI becomes! on a partial select keeps the trail" do
    base = Class.new(TestModel) do
      self.table_name = "rv_rows"
      include ConcernsOnRails::Models::Auditable
      auditable_by :price
      def self.name = "RvBase"
    end
    stub_const("RvBase", base)
    sub = Class.new(base) { def self.name = "RvSub" }
    stub_const("RvSub", sub)
    rec = base.create!(price: 1)
    partial = base.select(:id, :price, :type).find(rec.id)
    moved = partial.becomes!(RvSub)
    moved.price = 2
    moved.save!
    expect(base.find(rec.id).audit_trail.map { |e| e["to"] }).to eq([1, 2])
  end

  it "HASH parent's regenerate_token! after subclass re-declares with another type" do
    parent = Class.new(TestModel) do
      self.table_name = "rv_rows"
      self.inheritance_column = :_none
      include ConcernsOnRails::Hashable
      hashable_by :token, type: :uuid
    end
    child = Class.new(parent) { hashable_by :ref, type: :integer, length: 6 }
    rec = child.create!
    rec.regenerate_token!
    expect(rec.reload.token).to match(/\A\h{8}-/)
  end

  it "HASH same-class re-declaration leaves regenerate_<old>!" do
    klass = Class.new(TestModel) do
      self.table_name = "rv_rows"
      self.inheritance_column = :_none
      include ConcernsOnRails::Hashable
      hashable_by :token, type: :uuid
      hashable_by :ref, type: :integer, length: 6
    end
    rec = klass.create!
    p(respond_to_old: rec.respond_to?(:regenerate_token!), token_before: rec.token)
    rec.regenerate_token! if rec.respond_to?(:regenerate_token!)
    p(token_after: rec.reload.token, ref: rec.ref)
  end

  it "SEARCH search_rank with an interior NUL in order" do
    klass = Class.new(TestModel) do
      self.table_name = "rv_rows"
      self.inheritance_column = :_none
      include ConcernsOnRails::Models::Searchable
      searchable_by :name
    end
    klass.create!(name: "abc")
    expect { klass.search("a\u0000b").to_a }.not_to raise_error
    expect { klass.order(klass.search_rank("a\u0000b")).to_a }.not_to raise_error
  end

  it "EXP extend_expiry! with Duration/Rational/BigDecimal" do
    klass = Class.new(TestModel) do
      self.table_name = "rv_rows"
      self.inheritance_column = :_none
      include ConcernsOnRails::Models::Expirable
    end
    rec = klass.create!(expires_at: 1.hour.from_now)
    expect { rec.extend_expiry!(by: 1.month) }.not_to raise_error
    expect { rec.extend_expiry!(by: Rational(3, 2)) }.not_to raise_error
    expect { rec.extend_expiry!(by: BigDecimal("10")) }.not_to raise_error
    expect { rec.extend_expiry!(by: BigDecimal("NaN")) }.to raise_error(ArgumentError)
    expect { rec.extend_expiry!(by: BigDecimal("Infinity")) }.to raise_error(ArgumentError)
  end
end
