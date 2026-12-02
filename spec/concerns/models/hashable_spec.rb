require "spec_helper"

describe ConcernsOnRails::Hashable do
  before do
    ActiveRecord::Schema.define do
      create_table :orders, force: true do |t|
        t.string :name
        t.string :token
      end
    end

    class Order < TestModel
      include ConcernsOnRails::Hashable

      hashable_by :token
    end
  end

  after(:each) do
    ActiveRecord::Base.connection.tables.each do |table|
      next if table == "schema_migrations"

      ActiveRecord::Base.connection.drop_table(table)
    end

    %i[Order UuidOrder IntOrder CustomOrder PresetOrder NoColumnOrder BadTypeOrder BadCustomOrder
       PrefixedOrder ParamOrder].each do |const|
      Object.send(:remove_const, const) if Object.const_defined?(const)
    end
  end

  describe "default :hex" do
    it "auto-generates a hex token of length*2 on create" do
      order = Order.create!(name: "Widget")
      expect(order.token).to match(/\A[0-9a-f]{32}\z/)
    end

    it "generates distinct values for different records" do
      a = Order.create!(name: "A")
      b = Order.create!(name: "B")
      expect(a.token).not_to eq(b.token)
    end

    it "does not overwrite a value supplied by the caller" do
      order = Order.create!(name: "Manual", token: "preset-value")
      expect(order.token).to eq("preset-value")
    end

    it "defines a regenerate_<field>! method that replaces and persists the value" do
      order = Order.create!(name: "Roll")
      original = order.token
      order.regenerate_token!
      expect(order.reload.token).not_to eq(original)
      expect(order.token).to match(/\A[0-9a-f]{32}\z/)
    end
  end

  describe "type: :uuid" do
    it "generates an RFC 4122 UUID string" do
      ActiveRecord::Schema.define do
        create_table :uuid_orders, force: true do |t|
          t.string :external_id
        end
      end

      class UuidOrder < TestModel
        include ConcernsOnRails::Hashable

        hashable_by :external_id, type: :uuid
      end

      order = UuidOrder.create!
      expect(order.external_id).to match(/\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/)
    end
  end

  describe "type: :integer" do
    it "generates an integer with the configured digit length" do
      ActiveRecord::Schema.define do
        create_table :int_orders, force: true do |t|
          t.integer :code
        end
      end

      class IntOrder < TestModel
        include ConcernsOnRails::Hashable

        hashable_by :code, type: :integer, length: 6
      end

      100.times do
        order = IntOrder.create!
        expect(order.code).to be_a(Integer)
        expect(order.code).to be_between(0, 999_999)
      end
    end
  end

  describe "type: :custom" do
    it "samples only from the given alphabet and respects length" do
      ActiveRecord::Schema.define do
        create_table :custom_orders, force: true do |t|
          t.string :code
        end
      end

      alphabet = "ABCDEFGHJKMNPQRSTUVWXYZ23456789"

      class CustomOrder < TestModel
        include ConcernsOnRails::Hashable

        hashable_by :code, type: :custom, length: 8, alphabet: "ABCDEFGHJKMNPQRSTUVWXYZ23456789"
      end

      order = CustomOrder.create!
      expect(order.code.length).to eq(8)
      expect(order.code.chars.all? { |c| alphabet.include?(c) }).to be true
    end
  end

  describe "validation" do
    it "raises if the field does not exist on the table" do
      ActiveRecord::Schema.define do
        create_table :no_column_orders, force: true do |t|
          t.string :name
        end
      end

      expect do
        class NoColumnOrder < TestModel
          include ConcernsOnRails::Hashable

          hashable_by :missing_field
        end
      end.to raise_error(ArgumentError, /does not exist in the database/)
    end

    it "raises on an unknown type" do
      ActiveRecord::Schema.define do
        create_table :bad_type_orders, force: true do |t|
          t.string :token
        end
      end

      expect do
        class BadTypeOrder < TestModel
          include ConcernsOnRails::Hashable

          hashable_by :token, type: :base64
        end
      end.to raise_error(ArgumentError, /unknown type/)
    end

    it "raises when :custom is used without an alphabet" do
      ActiveRecord::Schema.define do
        create_table :bad_custom_orders, force: true do |t|
          t.string :code
        end
      end

      expect do
        class BadCustomOrder < TestModel
          include ConcernsOnRails::Hashable

          hashable_by :code, type: :custom, length: 8
        end
      end.to raise_error(ArgumentError, /requires a non-empty alphabet/)
    end

    it "raises when length is not positive" do
      ActiveRecord::Schema.define do
        create_table :bad_length_orders, force: true do |t|
          t.string :token
        end
      end

      expect do
        Class.new(TestModel) do
          self.table_name = "bad_length_orders"
          include ConcernsOnRails::Hashable

          hashable_by :token, length: 0
        end
      end.to raise_error(ArgumentError, /length must be a positive integer/)
    end
  end

  describe "unique: true with every draw colliding" do
    it "raises once the retries are exhausted" do
      ActiveRecord::Schema.define do
        create_table :stuck_orders, force: true do |t|
          t.string :token
        end
      end
      klass = Class.new(TestModel) do
        self.table_name = "stuck_orders"
        include ConcernsOnRails::Hashable

        hashable_by :token, unique: true
      end
      klass.create!(token: "taken-value")
      allow(SecureRandom).to receive(:hex).and_return("taken-value")

      expect { klass.create! }.to raise_error(RuntimeError, /could not generate a unique value for 'token' after 10 attempts/)
      expect(klass.count).to eq(1)
    end
  end

  describe "unique: true" do
    it "retries past an already-taken value, then succeeds" do
      ActiveRecord::Schema.define do
        create_table :unique_orders, force: true do |t|
          t.string :token
        end
      end

      klass = Class.new(TestModel) do
        self.table_name = "unique_orders"
        include ConcernsOnRails::Hashable

        hashable_by :token, unique: true
      end

      klass.create!(token: "taken-value")
      allow(SecureRandom).to receive(:hex).and_return("taken-value", "fresh-value")
      record = klass.create!
      expect(record.token).to eq("fresh-value")
    end
  end

  describe "prefix: and to_param: (public IDs)" do
    it "prepends prefix: to every generated value — Stripe-style IDs — and keeps uniqueness on the full value" do
      class PrefixedOrder < TestModel
        self.table_name = "orders"
        include ConcernsOnRails::Hashable

        hashable_by :token, type: :custom, length: 8, alphabet: "ABC123", prefix: "ord_", unique: true
      end

      order = PrefixedOrder.create!
      expect(order.token).to match(/\Aord_[ABC123]{8}\z/)
      before = order.token
      order.regenerate_token!
      expect(order.reload.token).to match(/\Aord_[ABC123]{8}\z/)
      expect(order.token).not_to eq(before)
      expect(PrefixedOrder.generate_hashable_value).to start_with("ord_")
      expect(PrefixedOrder.create!(token: "custom").token).to eq("custom") # explicit values are still respected
    end

    it "to_param: true makes the hashed field the URL parameter, falling back to the id" do
      class ParamOrder < TestModel
        self.table_name = "orders"
        include ConcernsOnRails::Hashable

        hashable_by :token, type: :uuid, to_param: true
      end

      order = ParamOrder.create!
      expect(order.to_param).to eq(order.token)
      expect(ParamOrder.new.to_param).to be_nil
      order.token = nil
      expect(order.to_param).to eq(order.id.to_s)
      expect(Order.create!.to_param).to match(/\A\d+\z/) # default unchanged
    end

    it "refuses to_param: true on a model that also uses Sluggable/friendly_id" do
      # friendly_id overrides to_param too, and which override wins depends
      # purely on the order the two concerns were included — so one of the two
      # features would silently stop working.
      ActiveRecord::Schema.define do
        create_table :slugged_orders, force: true do |t|
          t.string :name
          t.string :slug
          t.string :token
        end
      end

      expect do
        Class.new(TestModel) do
          self.table_name = "slugged_orders"
          include ConcernsOnRails::Sluggable
          include ConcernsOnRails::Hashable

          sluggable_by :name
          hashable_by :token, to_param: true
        end
      end.to raise_error(ArgumentError, %r{conflicts with Sluggable/friendly_id})
    end

    it "refuses the reverse declaration order too — Hashable first, Sluggable second" do
      # The Hashable-side guard cannot see friendly_id yet in this order, so
      # Sluggable carries the mirror guard; without it `to_param: true` would
      # be a silent no-op (FriendlyId::Model#to_param lands above Hashable's).
      ActiveRecord::Schema.define do
        create_table :slugged_orders, force: true do |t|
          t.string :name
          t.string :slug
          t.string :token
        end
      end

      expect do
        Class.new(TestModel) do
          self.table_name = "slugged_orders"
          include ConcernsOnRails::Hashable

          hashable_by :token, to_param: true

          include ConcernsOnRails::Sluggable
        end
      end.to raise_error(ArgumentError, /conflicts with Hashable's `to_param: true` on ':token'/)
    end

    it "validates prefix: and to_param: at class load" do
      build = lambda do |**opts|
        Class.new(TestModel) do
          self.table_name = "orders"
          include ConcernsOnRails::Hashable

          hashable_by :token, **opts
        end
      end
      expect { build.call(type: :integer, length: 6, prefix: "n") }
        .to raise_error(ArgumentError, /prefix: is not supported for type :integer/)
      expect { build.call(prefix: 42) }.to raise_error(ArgumentError, /prefix: must be a String/)
      expect { build.call(to_param: :yes) }.to raise_error(ArgumentError, /to_param: must be true or false/)
    end
  end

  describe "1.29 audit regressions" do
    def capture_sql
      statements = []
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*args| statements << args.last[:sql].to_s }
      yield
      statements
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber)
    end

    context "STI subclasses sharing the column" do
      before do
        ActiveRecord::Schema.define do
          create_table :sti_orders, force: true do |t|
            t.string :type
            t.string :token
          end
          add_index :sti_orders, :token, unique: true
        end
        Object.const_set(:StiOrder, Class.new(TestModel) do
          self.table_name = "sti_orders"
          include ConcernsOnRails::Hashable

          hashable_by :token, unique: true
        end)
        Object.const_set(:StiRushOrder, Class.new(StiOrder))
        Object.const_set(:StiBulkOrder, Class.new(StiOrder))
      end

      after do
        %i[StiRushOrder StiBulkOrder StiOrder].each { |c| Object.send(:remove_const, c) if Object.const_defined?(c) }
      end

      it "prechecks uniqueness across the whole table, not just the subclass" do
        StiRushOrder.create!(token: "taken")
        allow(StiBulkOrder).to receive(:generate_hashable_value).and_return("taken", "fresh")

        expect(StiBulkOrder.create!.token).to eq("fresh")
      end
    end

    context "regenerate_<field>! inside a caller's transaction" do
      before do
        ActiveRecord::Base.connection.add_index(:orders, :token, unique: true)
      end

      it "retries each candidate in its own savepoint (PostgreSQL aborts the transaction otherwise)" do
        taken = Order.create!(token: "taken")
        order = Order.create!
        allow(Order).to receive(:generate_hashable_value).and_return(taken.token, "fresh")

        statements = capture_sql do
          Order.transaction do
            Order.create!(name: "before", token: "b") # materialize the outer transaction
            order.regenerate_token!
            Order.create!(name: "after", token: "a")
          end
        end

        expect(order.reload.token).to eq("fresh")
        expect(Order.where(name: %w[before after]).count).to eq(2)
        expect(statements.grep(/\AROLLBACK TO SAVEPOINT/i).size).to eq(1)
      end
    end

    context "type: :custom alphabets" do
      def build(alphabet)
        Class.new(TestModel) do
          self.table_name = "orders"
          include ConcernsOnRails::Hashable

          hashable_by :token, type: :custom, length: 8, alphabet: alphabet
        end
      end

      it "de-duplicates a repeated character (removing the bias) and warns it will raise in 2.0" do
        expect(ConcernsOnRails.deprecator).to receive(:warn).with(/duplicate character\(s\) "a", "b".*raise in 2\.0/m)
        klass = build("abca1b")

        expect(klass.hashable_alphabet).to eq("abc1")
        expect(klass.create!.token).to match(/\A[abc1]{8}\z/)
      end

      it "does not warn for an alphabet without duplicates" do
        expect(ConcernsOnRails.deprecator).not_to receive(:warn)
        build("ABC123")
      end

      it "still rejects an alphabet that is all one character after de-duplication" do
        allow(ConcernsOnRails.deprecator).to receive(:warn)
        expect { build("ZZZ") }.to raise_error(ArgumentError, /at least 2 distinct characters/)
      end

      it "rejects an alphabet with fewer than two distinct characters" do
        expect { build("Z") }.to raise_error(ArgumentError, /at least 2 distinct characters/)
        expect { build("") }.to raise_error(ArgumentError, /non-empty alphabet/)
      end

      it "still accepts a proper alphabet" do
        expect(build("ABC123").create!.token).to match(/\A[ABC123]{8}\z/)
      end
    end

    context "declared on one STI subclass only (review of #111)" do
      before do
        ActiveRecord::Schema.define do
          create_table :sti_parcels, force: true do |t|
            t.string :type
            t.string :token
          end
          add_index :sti_parcels, :token, unique: true
        end
        Object.const_set(:StiParcel, Class.new(TestModel) { self.table_name = "sti_parcels" })
        Object.const_set(:StiTrackedParcel, Class.new(StiParcel) do
          include ConcernsOnRails::Hashable

          hashable_by :token, unique: true
        end)
      end

      after do
        %i[StiTrackedParcel StiParcel].each { |c| Object.send(:remove_const, c) if Object.const_defined?(c) }
      end

      it "generates, prechecks table-wide and regenerates on the declaring subclass" do
        StiParcel.create!(token: "taken")
        allow(StiTrackedParcel).to receive(:generate_hashable_value).and_return("taken", "fresh", "rolled")

        parcel = StiTrackedParcel.create!
        expect(parcel.token).to eq("fresh")
        expect(StiParcel.create!.token).to be_nil # the undeclared base generates nothing
        parcel.regenerate_token!
        expect(parcel.reload.token).to eq("rolled")
      end
    end
  end

  describe "regenerate_<field>! after a subclass re-declares another field" do
    it "rewrites the field it was generated for, not the subclass's" do
      ActiveRecord::Schema.define do
        create_table(:two_codes, force: true) { |t| t.string :token, :ref }
      end
      parent = Class.new(TestModel) do
        self.table_name = "two_codes"
        include ConcernsOnRails::Hashable
        hashable_by :token
      end
      child = Class.new(parent) { hashable_by :ref }
      record = child.create!(token: "keep-token", ref: "keep-ref")
      record.regenerate_token!
      record.reload
      expect(record.ref).to eq("keep-ref")
      expect(record.token).not_to eq("keep-token")
    end
  end

  describe "regenerate_<field>! keeps its own declaration's options (2026-12-02 review)" do
    before do
      ActiveRecord::Schema.define do
        create_table(:two_codes, force: true) { |t| t.string :token, :ref }
      end
    end

    it "generates with the declaring class's type after a subclass re-declares another field with another type" do
      parent = Class.new(TestModel) do
        self.table_name = "two_codes"
        include ConcernsOnRails::Hashable
        hashable_by :token, type: :uuid
      end
      child = Class.new(parent) { hashable_by :ref, type: :integer, length: 6 }
      record = child.create!
      record.regenerate_token!

      expect(record.reload.token).to match(/\A\h{8}-\h{4}-/)
    end

    it "keeps the prefix and length of its own declaration after a same-class re-declaration" do
      klass = Class.new(TestModel) do
        self.table_name = "two_codes"
        include ConcernsOnRails::Hashable
        hashable_by :token, type: :hex, length: 4, prefix: "t_"
        hashable_by :ref, type: :integer, length: 6
      end
      record = klass.create!
      record.regenerate_token!

      expect(record.reload.token).to match(/\At_\h{8}\z/)
    end
  end
end
