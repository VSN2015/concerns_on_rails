# frozen_string_literal: true

require "spec_helper"

describe ConcernsOnRails::Auditable do
  before(:each) do
    ActiveRecord::Schema.define do
      create_table :audit_products, force: true do |t|
        t.string :name
        t.integer :price
        t.string :status
        t.text :audit_log
        t.timestamps
      end
    end

    class AuditProduct < TestModel
      include ConcernsOnRails::Auditable

      auditable_by :price, :status
    end
  end

  after(:each) do
    ActiveRecord::Base.connection.tables.each do |table|
      next if table == "schema_migrations"

      ActiveRecord::Base.connection.drop_table(table)
    end
    Object.send(:remove_const, :AuditProduct) if defined?(AuditProduct)
  end

  describe ".auditable_by" do
    it "raises if the audit column does not exist" do
      ActiveRecord::Schema.define do
        create_table :no_audit_models, force: true do |t|
          t.integer :price
        end
      end

      expect do
        Class.new(TestModel) do
          self.table_name = "no_audit_models"
          include ConcernsOnRails::Auditable

          auditable_by :price
        end
      end.to raise_error(ArgumentError, /'audit_log' does not exist/)
    end

    it "raises if a tracked field column does not exist" do
      expect do
        Class.new(TestModel) do
          self.table_name = "audit_products"
          include ConcernsOnRails::Auditable

          auditable_by :nope
        end
      end.to raise_error(ArgumentError, /'nope' does not exist/)
    end

    it "raises when no fields are given" do
      expect do
        Class.new(TestModel) do
          self.table_name = "audit_products"
          include ConcernsOnRails::Auditable

          auditable_by
        end
      end.to raise_error(ArgumentError, /requires at least one field/)
    end

    it "raises when the audit column itself is tracked" do
      expect do
        Class.new(TestModel) do
          self.table_name = "audit_products"
          include ConcernsOnRails::Auditable

          auditable_by :audit_log
        end
      end.to raise_error(ArgumentError, /cannot track the audit column/)
    end

    it "raises when max_entries is not a positive Integer or nil" do
      [0, "10"].each do |bad|
        expect do
          Class.new(TestModel) do
            self.table_name = "audit_products"
            include ConcernsOnRails::Auditable

            auditable_by :price, max_entries: bad
          end
        end.to raise_error(ArgumentError, /max_entries must be a positive Integer or nil/)
      end
    end

    it "raises when max_value_length is not a positive Integer or nil" do
      [0, "10"].each do |bad|
        expect do
          Class.new(TestModel) do
            self.table_name = "audit_products"
            include ConcernsOnRails::Auditable

            auditable_by :price, max_value_length: bad
          end
        end.to raise_error(ArgumentError, /max_value_length must be a positive Integer or nil/)
      end
    end

    it "raises when actor is not callable" do
      expect do
        Class.new(TestModel) do
          self.table_name = "audit_products"
          include ConcernsOnRails::Auditable

          auditable_by :price, actor: "me"
        end
      end.to raise_error(ArgumentError, /actor must be callable/)
    end

    it "reconfigures on a second call (last wins) without double-recording" do
      AuditProduct.auditable_by :status
      p = AuditProduct.create!(price: 1, status: "new")
      expect(p.audit_trail.map { |e| e["field"] }).to eq(["status"])
      p.update!(status: "live")
      expect(p.audit_trail.size).to eq(2)
    end
  end

  describe "change capture" do
    it "records one entry per changed field on update" do
      p = AuditProduct.create!(name: "Widget", price: 100)
      p.update!(price: 200)
      expect(p.audit_trail.last).to include("field" => "price", "from" => 100, "to" => 200)
    end

    it "records from: nil entries on create" do
      p = AuditProduct.create!(price: 100, status: "new")
      expect(p.audit_trail.map { |e| e["field"] }).to contain_exactly("price", "status")
      expect(p.audit_trail.map { |e| e["from"] }).to eq([nil, nil])
    end

    it "shares one timestamp when several tracked fields change in one save" do
      p = travel_to(Time.utc(2026, 6, 10, 12, 0, 0)) { AuditProduct.create!(price: 1, status: "new") }
      expect(p.audit_trail.map { |e| e["at"] }.uniq).to eq(["2026-06-10T12:00:00.000000Z"])
    end

    it "ignores changes to untracked fields" do
      p = AuditProduct.create!(name: "a", price: 1)
      before_trail = p.audit_trail
      p.update!(name: "b")
      expect(p.reload.audit_trail).to eq(before_trail)
    end

    it "leaves the audit column untouched when nothing tracked changed" do
      p = AuditProduct.create!(name: "a")
      expect(p.reload[:audit_log]).to be_nil
      p.update!(name: "b")
      expect(p.reload[:audit_log]).to be_nil
    end

    it "stamps at as ISO8601 UTC with microseconds" do
      travel_to(Time.utc(2026, 6, 10, 12, 34, 56)) do
        p = AuditProduct.create!(price: 1)
        expect(p.audit_trail.first["at"]).to eq("2026-06-10T12:34:56.000000Z")
      end
    end
  end

  context "with time and decimal fields" do
    before do
      ActiveRecord::Schema.define do
        create_table :audit_shipments, force: true do |t|
          t.datetime :shipped_at
          t.decimal :cost, precision: 10, scale: 2
          t.text :audit_log
        end
      end

      class AuditShipment < TestModel
        include ConcernsOnRails::Auditable

        auditable_by :shipped_at, :cost
      end
    end

    after { Object.send(:remove_const, :AuditShipment) if defined?(AuditShipment) }

    it "serializes times as ISO8601 strings and decimals as plain number strings" do
      s = AuditShipment.create!(shipped_at: Time.utc(2026, 1, 2, 3, 4, 5), cost: BigDecimal("19.99"))
      by_field = s.audit_trail.to_h { |e| [e["field"], e["to"]] }
      expect(by_field["shipped_at"]).to eq("2026-01-02T03:04:05Z")
      expect(by_field["cost"]).to eq("19.99")
    end

    # Time#utc converts its receiver IN PLACE, and the tracked value IS the
    # record's attribute (the caller's own Time). It was rewritten to UTC, and
    # a frozen one raised FrozenError out of before_save.
    it "records a frozen non-UTC Time and never touches the value it was handed" do
      frozen = Time.new(2026, 1, 2, 10, 4, 5, "+07:00").freeze
      s = AuditShipment.create!(shipped_at: frozen)
      expect(s.audit_trail.first["to"]).to eq("2026-01-02T03:04:05Z")

      local = Time.new(2026, 1, 2, 10, 4, 5, "+07:00")
      AuditShipment.create!(shipped_at: local)
      expect(local.utc_offset).to eq(7 * 3600)
    end
  end

  describe "Date and Symbol values" do
    before do
      ActiveRecord::Schema.define do
        create_table :audit_events, force: true do |t|
          t.date :due_on
          t.string :kind
          t.text :audit_log
        end
      end

      stub_const("AuditEvent", Class.new(TestModel) do
        self.table_name = "audit_events"
        include ConcernsOnRails::Auditable

        auditable_by :due_on, :kind, actor: -> { :system_job }
      end)
    end

    it "records a Date as an ISO8601 date and a Symbol actor as its string" do
      event = AuditEvent.create!(due_on: Date.new(2026, 3, 9))
      event.update!(due_on: Date.new(2026, 4, 1))
      entry = event.audit_trail.find { |e| e["field"] == "due_on" && e["from"] }
      expect([entry["from"], entry["to"]]).to eq(%w[2026-03-09 2026-04-01])

      # The actor callable's Symbol result is the one Symbol that reaches the serializer.
      expect(entry["by"]).to eq("system_job")
    end
  end

  describe "actor" do
    before do
      class AuditEdit < TestModel
        self.table_name = "audit_products"
        include ConcernsOnRails::Auditable

        auditable_by :price, actor: -> { "#{name}-editor" }
      end
    end

    after { Object.send(:remove_const, :AuditEdit) if defined?(AuditEdit) }

    it "records by from the actor proc, instance_exec'd on the record" do
      e = AuditEdit.create!(name: "alice", price: 1)
      expect(e.audit_trail.first["by"]).to eq("alice-editor")
    end

    it "omits by when the actor returns nil" do
      klass = Class.new(TestModel) do
        self.table_name = "audit_products"
        include ConcernsOnRails::Auditable

        auditable_by :price, actor: -> {}
      end
      rec = klass.create!(price: 1)
      expect(rec.audit_trail.first).not_to have_key("by")
    end

    it "omits by when no actor is configured" do
      p = AuditProduct.create!(price: 1)
      expect(p.audit_trail.first).not_to have_key("by")
    end

    # The macro validates actor: with respond_to?(:call), but every Proc was
    # instance_exec'd — so a `->(record)` lambda raised ArgumentError on
    # every save. It is called with the record (Support::Callable).
    it "calls a ->(record) actor lambda with the record" do
      klass = Class.new(TestModel) do
        self.table_name = "audit_products"
        include ConcernsOnRails::Auditable

        auditable_by :price, actor: ->(record) { "editor-#{record.price}" }
      end
      rec = klass.create!(price: 1)
      rec.update!(price: 2)

      expect(rec.audit_trail.map { |entry| entry["by"] }).to eq(%w[editor-1 editor-2])
    end

    it "passes the record to a callable object whose #call takes it" do
      actor = Class.new { def call(record) = "svc-#{record.name}" }.new
      klass = Class.new(TestModel) do
        self.table_name = "audit_products"
        include ConcernsOnRails::Auditable

        auditable_by :price, actor: actor
      end

      expect(klass.create!(name: "bob", price: 1).audit_trail.first["by"]).to eq("svc-bob")
    end
  end

  describe "#audit_trail" do
    it "returns [] for a blank column" do
      expect(AuditProduct.new.audit_trail).to eq([])
    end

    it "returns [] for corrupt or non-array JSON" do
      p = AuditProduct.create!(name: "x")
      p.update_column(:audit_log, "{oops")
      expect(p.reload.audit_trail).to eq([])
      p.update_column(:audit_log, '{"a":1}')
      expect(p.reload.audit_trail).to eq([])
    end

    it "returns entries oldest first across multiple saves" do
      p = AuditProduct.create!(price: 1)
      p.update!(price: 2)
      p.update!(price: 3)
      expect(p.audit_trail.map { |e| e["to"] }).to eq([1, 2, 3])
    end

    it "is not answered stale after an in-place edit of the audit column" do
      p = AuditProduct.create!(price: 1).reload
      expect(p.audit_trail.size).to eq(1)

      p.audit_log.replace("[]")
      p.save!

      expect(AuditProduct.find(p.id).audit_trail).to eq([])
      expect(p.audit_trail).to eq([])
    end
  end

  describe "#last_change_for" do
    it "returns the most recent entry for the field" do
      p = AuditProduct.create!(price: 1)
      p.update!(price: 2)
      expect(p.last_change_for(:price)).to include("from" => 1, "to" => 2)
    end

    it "returns nil for a never-changed or unknown field" do
      p = AuditProduct.create!(price: 1)
      expect(p.last_change_for(:status)).to be_nil
      expect(p.last_change_for(:bogus)).to be_nil
    end
  end

  describe "#audited_changes_since" do
    it "returns only entries at or after the given time" do
      p = travel_to(Time.utc(2026, 6, 1, 12, 0, 0)) { AuditProduct.create!(price: 1) }
      travel_to(Time.utc(2026, 6, 9, 12, 0, 0)) { p.update!(price: 2) }
      expect(p.audited_changes_since(Time.utc(2026, 6, 5)).map { |e| e["to"] }).to eq([2])
    end

    it "separates edits made within the same second (1.29 audit)" do
      allow(Time).to receive(:now).and_return(Time.utc(2026, 6, 1, 12, 0, 0, 200_000))
      p = AuditProduct.create!(price: 1)
      allow(Time).to receive(:now).and_return(Time.utc(2026, 6, 1, 12, 0, 0, 700_000))
      p.update!(price: 2)

      expect(p.audit_trail.map { |e| e["at"] }).to eq(%w[2026-06-01T12:00:00.200000Z 2026-06-01T12:00:00.700000Z])
      expect(p.audited_changes_since(Time.utc(2026, 6, 1, 12, 0, 0, 500_000)).map { |e| e["to"] }).to eq([2])
    end

    it "still reads second-precision entries written before 1.29, counting their whole second" do
      legacy = [
        { "field" => "price", "from" => nil, "to" => 1, "at" => "2026-06-01T11:59:59Z" },
        { "field" => "price", "from" => 1, "to" => 2, "at" => "2026-06-01T12:00:00Z" }
      ]
      p = AuditProduct.create!(name: "legacy")
      p.update_column(:audit_log, JSON.generate(legacy))

      # The legacy stamp only says "some time during 12:00:00", so an edit in
      # that second is not missed by a sub-second cutoff.
      expect(p.audited_changes_since(Time.utc(2026, 6, 1, 12, 0, 0, 500_000)).map { |e| e["to"] }).to eq([2])
      expect(p.audited_changes_since(Time.utc(2026, 6, 1, 12, 0, 1)).map { |e| e["to"] }).to eq([])
      expect(p.audited_changes_since(Time.utc(2026, 6, 1)).map { |e| e["to"] }).to eq([1, 2])
    end

    # Date#to_time and String#to_time use the process's zone (ENV["TZ"]), so
    # on a UTC server an app in Tokyo lost the first 9 hours of "today".
    context "with Time.zone ahead of the system zone (2026-10-08 audit)" do
      around do |example|
        previous_tz = ENV.fetch("TZ", nil)
        ENV["TZ"] = "UTC"
        Time.use_zone("Tokyo") { example.run }
      ensure
        ENV["TZ"] = previous_tz
      end

      # Created 2026-10-07 19:00 Tokyo; changed 2026-10-08 01:00 Tokyo
      # (2026-10-07 16:00 UTC), which is "today" in the app's zone.
      let(:product) do
        travel_to(Time.utc(2026, 10, 7, 10)) { AuditProduct.create!(price: 1) }.tap do |p|
          travel_to(Time.utc(2026, 10, 7, 16)) { p.update!(price: 2) }
        end
      end

      it "cuts a Date at midnight in Time.zone" do
        expect(product.audited_changes_since(Date.new(2026, 10, 8)).map { |e| e["to"] }).to eq([2])
      end

      it "reads a zone-less String in Time.zone" do
        expect(product.audited_changes_since("2026-10-08").map { |e| e["to"] }).to eq([2])
        expect(product.audited_changes_since("2026-10-08 00:30").map { |e| e["to"] }).to eq([2])
        expect(product.audited_changes_since("2026-10-08 01:30").map { |e| e["to"] }).to eq([])
        expect(product.audited_changes_since("2026-10-07T15:00:00Z").map { |e| e["to"] }).to eq([2])
      end

      it "refuses a String that names no time" do
        expect { product.audited_changes_since("junk") }.to raise_error(ArgumentError, /cannot be parsed as a time/)
      end
    end
  end

  describe "max_entries trimming" do
    before do
      class AuditTrim < TestModel
        self.table_name = "audit_products"
        include ConcernsOnRails::Auditable

        auditable_by :price, max_entries: 2
      end
    end

    after { Object.send(:remove_const, :AuditTrim) if defined?(AuditTrim) }

    it "keeps only the newest entries" do
      p = AuditTrim.create!(price: 1)
      p.update!(price: 2)
      p.update!(price: 3)
      expect(p.audit_trail.map { |e| e["to"] }).to eq([2, 3])
    end

    it "keeps everything with max_entries: nil" do
      klass = Class.new(TestModel) do
        self.table_name = "audit_products"
        include ConcernsOnRails::Auditable

        auditable_by :price, max_entries: nil
      end
      p = klass.create!(price: 1)
      210.times { |i| p.update!(price: i + 2) }
      expect(p.audit_trail.size).to eq(211)
    end
  end

  describe "max_value_length truncation" do
    before do
      class AuditNote < TestModel
        self.table_name = "audit_products"
        include ConcernsOnRails::Auditable

        auditable_by :status, max_value_length: 4
      end
    end

    after { Object.send(:remove_const, :AuditNote) if defined?(AuditNote) }

    it "truncates long string values to the limit with a trailing ellipsis" do
      n = AuditNote.create!(status: "approved")
      n.update!(status: "rejected")
      entry = n.audit_trail.last
      expect(entry["from"]).to eq("appr…")
      expect(entry["to"]).to eq("reje…")
    end

    it "leaves values at or under the limit unchanged" do
      n = AuditNote.create!(status: "done")
      expect(n.audit_trail.first["to"]).to eq("done")
    end

    it "does not truncate non-string values" do
      klass = Class.new(TestModel) do
        self.table_name = "audit_products"
        include ConcernsOnRails::Auditable

        auditable_by :price, max_value_length: 2
      end
      rec = klass.create!(price: 12_345)
      expect(rec.audit_trail.first["to"]).to eq(12_345)
    end
  end

  describe "#clear_audit_trail!" do
    it "nils the column without recording a new entry" do
      p = AuditProduct.create!(price: 1)
      expect(p.audit_trail).not_to be_empty
      p.clear_audit_trail!
      expect(p.reload[:audit_log]).to be_nil
      expect(p.audit_trail).to eq([])
    end

    it "raises a labeled error on a new record" do
      expect { AuditProduct.new.clear_audit_trail! }
        .to raise_error(ArgumentError, /clear_audit_trail! cannot be called on a new record/)
    end
  end

  describe "aborted saves" do
    it "does not duplicate entries when a later before_save aborts and the save is retried" do
      klass = Class.new(TestModel) do
        self.table_name = "audit_products"
        include ConcernsOnRails::Auditable

        auditable_by :price

        attr_accessor :block_save

        before_save { throw :abort if block_save }
      end

      rec = klass.create!(price: 1)
      rec.block_save = true
      rec.price = 2
      expect(rec.save).to be(false)
      rec.block_save = false
      rec.save!
      expect(rec.audit_trail.map { |e| e["to"] }).to eq([1, 2])
    end
  end

  # JSON.parse on a native json column's value — already an Array, e.g. from
  # `default: []` — raised TypeError, so every tracked save failed.
  describe "a native json trail column" do
    before do
      ActiveRecord::Schema.define do
        create_table :audit_docs, force: true do |t|
          t.string :title
          t.string :note
          # MySQL rejects a literal DEFAULT on a JSON column.
          if TestDatabase.mysql?
            t.json :audit_log
          else
            t.json :audit_log, default: []
          end
        end
      end
    end

    let(:klass) do
      Class.new(TestModel) do
        self.table_name = "audit_docs"
        include ConcernsOnRails::Auditable

        auditable_by :title
      end
    end

    def stored_trail(record)
      raw = ActiveRecord::Base.connection.select_value(
        "SELECT #{TestDatabase.quoted_column('audit_log')} FROM #{TestDatabase.quoted_table('audit_docs')} " \
        "WHERE #{TestDatabase.quoted_column('id')} = #{record.id}"
      )
      raw.is_a?(String) ? JSON.parse(raw) : raw
    end

    it "records creates and updates on a column that already holds an Array" do
      doc = klass.new(title: "a")
      doc.audit_log = [] # what `default: []` hands a new record
      doc.save!
      doc.update!(title: "b")

      expect(doc.reload.audit_trail.map { |entry| entry["to"] }).to eq(%w[a b])
    end

    # Assigning the JSON String to a json attribute stored a JSON *string*
    # scalar holding the encoded trail, not the array itself.
    it "stores the trail as a JSON array, not a double-encoded string" do
      doc = klass.create!(title: "a")

      expect(stored_trail(doc)).to match([hash_including("field" => "title", "to" => "a")])
    end

    # On a json column the decoded entries were the attribute value's own
    # Hashes (a text column's come from JSON.parse, detached), so editing a
    # returned entry was an in-place change the next save persisted.
    it "does not let an edit of a returned entry rewrite the stored history" do
      doc = klass.find(klass.create!(title: "a").id)

      doc.audit_trail.first["to"] = "forged"
      doc.last_change_for(:title)["from"] = "forged"
      doc.update!(note: "untracked save")

      stored = klass.find(doc.id).audit_trail.first
      expect(stored.values_at("from", "to")).to eq([nil, "a"])
    end

    it "is not answered stale after an in-place edit of a nested entry of the column" do
      doc = klass.find(klass.create!(title: "a").id)
      expect(doc.audit_trail.first["to"]).to eq("a")

      doc.audit_log.first["to"] = "edited"

      expect(doc.audit_trail.first["to"]).to eq("edited")
    end

    it "still reads (and extends) a trail stored double-encoded by an earlier version" do
      doc = klass.create!(title: "a")
      legacy = JSON.generate([{ "field" => "title", "from" => nil, "to" => "a", "at" => Time.now.utc.iso8601(6) }])
      doc.update_column(:audit_log, legacy) # a String into a json column: stored as a JSON string scalar
      doc = klass.find(doc.id)
      expect(doc.audit_trail.map { |entry| entry["to"] }).to eq(%w[a])

      doc.update!(title: "b")
      upgraded = klass.find(doc.id)
      expect(upgraded.audit_trail.map { |entry| entry["to"] }).to eq(%w[a b])
      expect(upgraded.audit_log).to be_a(Array) # rewritten as a real array
    end
  end

  # A host-`serialize`d text column is handed the Array (its coder encodes
  # it), and a plain JSON string written there earlier still reads.
  describe "a serialized (YAML) trail column" do
    let(:klass) do
      Class.new(TestModel) do
        self.table_name = "audit_products"
        if ActiveRecord.version >= Gem::Version.new("7.1")
          serialize :audit_log, coder: YAML
        else
          serialize :audit_log
        end
        include ConcernsOnRails::Auditable

        auditable_by :name
      end
    end

    it "round-trips the trail and keeps reading a legacy JSON string row" do
      record = klass.create!(name: "a")
      record.update!(name: "b")
      expect(record.reload.audit_trail.map { |entry| entry["to"] }).to eq(%w[a b])

      record.update_column(:audit_log, JSON.generate([{ "field" => "name", "to" => "legacy" }]))
      record.reload.update!(name: "c")
      expect(record.reload.audit_trail.map { |entry| entry["to"] }).to eq(%w[legacy c])
    end
  end

  context "with non-finite float values" do
    before do
      ActiveRecord::Schema.define do
        create_table :audit_metrics, force: true do |t|
          t.float :score
          t.text :audit_log
        end
      end

      class AuditMetric < TestModel
        include ConcernsOnRails::Auditable

        auditable_by :score
      end
    end

    after { Object.send(:remove_const, :AuditMetric) if defined?(AuditMetric) }

    # The capture hook is driven directly rather than through save!, because a
    # non-finite Float cannot reach a MySQL float column at all: the mysql2
    # adapter has prepared statements off by default, so the value goes through
    # ActiveRecord's generic `quote`, whose `when Numeric then value.to_s` emits
    # a bare `NaN` that MySQL reads as a column name ("Unknown column 'NaN' in
    # 'field list'"). SQLite quotes non-finite numerics as string literals and
    # PostgreSQL binds them as parameters into a float8 that accepts NaN, so
    # only MySQL trips — on the column, not on the trail. What is under test
    # here is the JSON coercion inside the before_save hook, which is the same
    # on every adapter and must not let JSON.generate raise.
    it "stores NaN and Infinity as strings instead of raising" do
      m = AuditMetric.create!(score: 1.0)

      m.score = Float::NAN
      expect { m.send(:auditable_capture_changes) }.not_to raise_error
      expect(m.audit_trail.last["to"]).to eq("NaN")

      m.score = Float::INFINITY
      m.send(:auditable_capture_changes)
      expect(m.audit_trail.last["to"]).to eq("Infinity")
    end
  end

  describe "callback-skipping writes (gotcha)" do
    it "does not record changes made via update_columns" do
      p = AuditProduct.create!(price: 1)
      p.update_columns(price: 99)
      expect(p.reload.audit_trail.map { |e| e["to"] }).to eq([1])
    end
  end
  describe "actor defaults (gem-wide audit_actor, actor: false, Symbol actors)" do
    before do
      ActiveRecord::Schema.define do
        create_table :audited_docs, force: true do |t|
          t.string :title
          t.string :editor_email
          t.text :audit_log
        end
      end
    end

    after { ConcernsOnRails.config.audit_actor = nil }

    def doc_class(**options)
      Class.new(TestModel) do
        self.table_name = "audited_docs"
        include ConcernsOnRails::Auditable

        auditable_by :title, **options
      end
    end

    it "falls back to the gem-wide audit_actor when the model passes no actor:" do
      ConcernsOnRails.setup { |c| c.audit_actor = -> { "system@example.com" } }
      doc = doc_class.create!(title: "a")
      expect(doc.audit_trail.last["by"]).to eq("system@example.com")
      expect(doc.class.auditable_actor).to be_nil # the unset sentinel never leaks to the reader
    end

    it "actor: nil explicitly still means 'never record who', even once a fallback is configured" do
      ConcernsOnRails.setup { |c| c.audit_actor = -> { "global" } }
      doc = doc_class(actor: nil).create!(title: "a")
      expect(doc.audit_trail.last).not_to have_key("by")
      expect(doc.class.auditable_actor).to be_nil
    end

    it "calls a non-Proc callable actor instead of instance_exec'ing it" do
      callable = Class.new do
        def call
          "service@example.com"
        end
      end.new

      ConcernsOnRails.setup { |c| c.audit_actor = callable }
      expect(doc_class.create!(title: "a").audit_trail.last["by"]).to eq("service@example.com")
      expect(doc_class(actor: callable).create!(title: "b").audit_trail.last["by"]).to eq("service@example.com")
    end

    it "instance_execs the gem-wide actor on the record (record attributes and globals in scope)" do
      ConcernsOnRails.setup { |c| c.audit_actor = -> { editor_email } }
      doc = doc_class.create!(title: "a", editor_email: "e@x.com")
      expect(doc.audit_trail.last["by"]).to eq("e@x.com")
    end

    it "lets a model-level actor: win over the gem-wide default" do
      ConcernsOnRails.setup { |c| c.audit_actor = -> { "global" } }
      doc = doc_class(actor: -> { "local" }).create!(title: "a")
      expect(doc.audit_trail.last["by"]).to eq("local")
    end

    it "actor: false opts one model out of the gem-wide default" do
      ConcernsOnRails.setup { |c| c.audit_actor = -> { "global" } }
      doc = doc_class(actor: false).create!(title: "a")
      expect(doc.audit_trail.last).not_to have_key("by")
      expect(doc.class.auditable_actor).to be(false)
    end

    it "actor: with a Symbol calls that method on the record (by omitted when it returns nil)" do
      doc = doc_class(actor: :editor_email).create!(title: "a", editor_email: "sym@x.com")
      expect(doc.audit_trail.last["by"]).to eq("sym@x.com")

      blank = doc_class(actor: :editor_email).create!(title: "b")
      expect(blank.audit_trail.last).not_to have_key("by")
    end

    it "resolves the gem-wide actor lazily, per save" do
      doc = doc_class.create!(title: "a")
      expect(doc.audit_trail.last).not_to have_key("by")

      ConcernsOnRails.setup { |c| c.audit_actor = -> { "later" } }
      doc.update!(title: "b")
      expect(doc.audit_trail.last["by"]).to eq("later")
    end

    it "JSON-coerces the resolved actor (a Hash of ids is fine)" do
      ConcernsOnRails.setup { |c| c.audit_actor = -> { { id: 7, type: :User } } }
      doc = doc_class.create!(title: "a")
      expect(doc.audit_trail.last["by"]).to eq("id" => 7, "type" => "User")
    end

    it "raises a named ArgumentError when a Symbol actor names no method on the record" do
      doc = doc_class(actor: :missing_editor).new(title: "a")
      expect { doc.save! }
        .to raise_error(ArgumentError, /Auditable: actor :missing_editor is not a method/)
    end

    it "rejects an actor: that is neither callable, a Symbol, nil nor false" do
      expect { doc_class(actor: "nope") }.to raise_error(ArgumentError, /actor must be callable.*Symbol.*nil or false/)
    end

    it "rejects a non-callable gem-wide audit_actor when it is set" do
      expect { ConcernsOnRails.setup { |c| c.audit_actor = "nope" } }
        .to raise_error(ArgumentError, /audit_actor must be callable/)
      expect(ConcernsOnRails.config.audit_actor).to be_nil
    end
  end

  describe "non-Proc actors with an optional/forwarding #call (called bare, as before Support::Callable)" do
    before do
      ActiveRecord::Schema.define do
        create_table :forwarding_actor_audits, force: true do |t|
          t.integer :price
          t.text :audit_log
        end
      end
    end

    after do
      ConcernsOnRails.config.audit_actor = nil
      ActiveRecord::Base.connection.drop_table(:forwarding_actor_audits)
    end

    # delegate generates `def user_id(...)`: Method#arity -1. Handing it the
    # record raised ArgumentError on every audited save, app-wide.
    it "calls a delegate-generated Method bare (gem-wide audit_actor)" do
      holder = Module.new do
        class << self
          def user = Struct.new(:id).new(7)
          delegate :id, to: :user, prefix: true
        end
      end
      ConcernsOnRails.setup { |c| c.audit_actor = holder.method(:user_id) }
      klass = Class.new(TestModel) do
        self.table_name = "forwarding_actor_audits"
        include ConcernsOnRails::Models::Auditable

        auditable_by :price
      end

      record = klass.create!(price: 1)
      expect(record.audit_trail.first["by"]).to eq(7)
    end

    it "calls a variadic callable object bare (model-level actor:)" do
      forwarding = Class.new do
        def call(...) = actor_id(...)
        def actor_id = "svc"
      end.new
      klass = Class.new(TestModel) do
        self.table_name = "forwarding_actor_audits"
        include ConcernsOnRails::Models::Auditable

        auditable_by :price, actor: forwarding
      end

      expect(klass.create!(price: 1).audit_trail.first["by"]).to eq("svc")
    end
  end

  describe "a record loaded without the audit column (partial select)" do
    before do
      ActiveRecord::Schema.define do
        create_table :partial_audit_rows, force: true do |t|
          t.integer :price
          t.text :audit_log
        end
      end
    end

    after { ActiveRecord::Base.connection.drop_table(:partial_audit_rows) }

    it "keeps the stored trail and appends to it" do
      klass = Class.new(TestModel) do
        self.table_name = "partial_audit_rows"
        include ConcernsOnRails::Models::Auditable

        auditable_by :price
      end
      rec = klass.create!(price: 1)
      rec.update!(price: 2)

      klass.select(:id, :price).find(rec.id).update!(price: 3)

      expect(klass.find(rec.id).audit_trail.map { |e| e["to"] }).to eq([1, 2, 3])
    end
  end

  describe "partial-select records (2026-12-02 review)" do
    before do
      ActiveRecord::Schema.define do
        create_table :partial_retry_rows, force: true do |t|
          t.string :type
          t.integer :price
          t.string :name
          t.text :audit_log
        end
        add_index :partial_retry_rows, :name, unique: true
      end
    end

    let(:base) do
      Class.new(TestModel) do
        self.table_name = "partial_retry_rows"
        include ConcernsOnRails::Models::Auditable

        auditable_by :price
        def self.name = "PartialRetryBase"
      end
    end

    it "keeps the trail when a failed write is retried on the same partial-select instance" do
      base.create!(price: 0, name: "taken")
      rec = base.create!(price: 1, name: "mine")
      rec.update!(price: 2)
      partial = base.select(:id, :price, :name).find(rec.id)
      partial.price = 3
      partial.name = "taken"
      expect { partial.save! }.to raise_error(ActiveRecord::RecordNotUnique)
      partial.name = "mine2"
      partial.save!

      expect(base.find(rec.id).audit_trail.map { |e| e["to"] }).to eq([1, 2, 3])
    end

    it "starts from an empty trail when the loaded column is genuinely NULL and a save was rolled back" do
      base.create!(price: 0, name: "taken")
      rec = base.new(name: "mine")
      rec.save!(validate: false)
      rec.update_column(:audit_log, nil)
      rec = base.find(rec.id)
      rec.price = 5
      rec.name = "taken"
      expect { rec.save! }.to raise_error(ActiveRecord::RecordNotUnique)
      rec.name = "mine2"
      rec.save!

      expect(base.find(rec.id).audit_trail.map { |e| e["to"] }).to eq([5])
    end

    it "reads the trail through the STI base after becomes! to a subclass" do
      stub_const("PartialRetryBase", base)
      sub = Class.new(base) { def self.name = "PartialRetrySub" }
      stub_const("PartialRetrySub", sub)
      rec = base.create!(price: 1)
      moved = base.select(:id, :price, :type).find(rec.id).becomes!(sub)
      moved.price = 2
      moved.save!

      expect(base.find(rec.id).audit_trail.map { |e| e["to"] }).to eq([1, 2])
    end
  end
end
