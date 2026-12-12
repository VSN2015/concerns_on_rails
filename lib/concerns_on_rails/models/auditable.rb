require "active_support/concern"
require "concerns_on_rails/core"
require "concerns_on_rails/support/column_guard"
require "concerns_on_rails/support/callable"
require "concerns_on_rails/support/time_value"
require "concerns_on_rails/support/native_json"
require "concerns_on_rails/support/primary_key"
require "concerns_on_rails/support/write_boundary"
require "bigdecimal"
require "json"

module ConcernsOnRails
  module Models
    # Lightweight change history ("paper_trail-lite") stored as JSON entries in
    # a single text column on the same table — no extra tables, no versioning
    # engine — so it works on any database, including SQLite. A native
    # json/jsonb column works too (the trail is stored as a JSON array).
    #
    #   class Product < ApplicationRecord
    #     include ConcernsOnRails::Auditable
    #
    #     auditable_by :price, :status                       # default column :audit_log
    #     # auditable_by :price, into: :history,
    #     #              actor: -> { Current.user&.email },  # stamps "by"
    #     #              max_entries: 50,                    # keep the newest 50
    #     #              max_value_length: 120               # truncate long from/to strings
    #   end
    #
    #   product.update!(price: 200)
    #   product.audit_trail
    #   # => [{"field"=>"price", "from"=>100, "to"=>200,
    #   #      "at"=>"2026-06-10T12:34:56Z", "by"=>"admin@shop.com"}]
    #   product.last_change_for(:price)            # newest entry for one field
    #   product.audited_changes_since(1.day.ago)
    #   product.clear_audit_trail!                 # wipe the column (skips callbacks)
    #
    # Actor resolution ("by"): a model's `actor:` (a callable — `-> { ... }` is
    # instance_exec'd on the record, `->(record) { ... }` is called with it —
    # or a Symbol naming a record method) wins; otherwise the
    # gem-wide fallback `ConcernsOnRails.setup { |c| c.audit_actor = -> {
    # Current.user&.id } }` applies to every audited model at once. Only a
    # model that passes no `actor:` at all takes that fallback — an explicit
    # `actor: nil` (or `actor: false`) keeps meaning "never record who".
    #
    # Notes:
    #   * One entry per changed field per save; creates record `"from" => nil`.
    #     "by" is omitted entirely when no actor is configured (or it returns nil).
    #   * Entries are appended in the same INSERT/UPDATE, captured at the write
    #     boundary (Support::WriteBoundary) after every before_* callback, so
    #     they record the values actually written — no extra queries. Writes
    #     that skip callbacks (update_column(s), touch, increment!) are NOT
    #     audited.
    #   * Values are JSON-coerced: times → ISO8601 UTC strings, BigDecimal →
    #     plain numeric string, symbols → strings. With `max_value_length:`,
    #     String values longer than the limit are stored as the first N
    #     characters plus a trailing "…" (non-strings are never truncated).
    #   * A String that is not valid UTF-8 (a binary digest, also one nested in
    #     an Array/Hash value) is stored as "base64:<strict Base64 of its
    #     bytes>" instead of failing the save; a real String starting with
    #     "base64:" is indistinguishable from it. Binary text that is valid
    #     UTF-8 is stored as that text. `max_value_length:` keeps the first N
    #     BYTES of such a blob, then the "…" after the Base64.
    #   * A corrupt or non-array column decodes as [] and is overwritten on the
    #     next tracked save. Concurrent saves of one row are last-writer-wins.
    #   * New entries are built on the PERSISTED trail (so an aborted save
    #     can't duplicate entries on retry). Assigning the audit column by
    #     hand in the same save as a tracked change is therefore ignored —
    #     use clear_audit_trail! to reset it.
    #   * Reach for paper_trail/audited when you need reify/undo, who-dunnit
    #     queries across models, or association tracking.
    module Auditable
      extend ActiveSupport::Concern

      LABEL = "ConcernsOnRails::Models::Auditable".freeze
      # ActiveModel's "original never loaded" marker (a private nodoc constant, same on Rails 6.0-8.1).
      AUDIT_UNLOADED = ActiveModel::Attribute.const_get(:Uninitialized).const_get(:UNINITIALIZED_ORIGINAL_VALUE)
      DEFAULT_INTO = :audit_log
      DEFAULT_MAX_ENTRIES = 200
      # Distinguishes "actor: not passed" (take the gem-wide fallback) from an
      # explicit `actor: nil` (never stamp "by"); never leaks to the reader.
      UNSET = Object.new

      included do
        class_attribute :auditable_fields, instance_accessor: false, default: []
        class_attribute :auditable_into, instance_accessor: false, default: DEFAULT_INTO
        class_attribute :auditable_actor, instance_accessor: false, default: nil
        class_attribute :auditable_actor_set, instance_accessor: false, default: false
        class_attribute :auditable_max_entries, instance_accessor: false, default: DEFAULT_MAX_ENTRIES
        class_attribute :auditable_max_value_length, instance_accessor: false, default: nil

        include ConcernsOnRails::Support::WriteBoundary
      end

      module ClassMethods
        include ConcernsOnRails::Support::ColumnGuard

        # Configure the tracked fields and the audit column. See the module docs.
        def auditable_by(*fields, into: DEFAULT_INTO, actor: UNSET, max_entries: DEFAULT_MAX_ENTRIES, max_value_length: nil)
          fields = fields.flatten.map(&:to_sym).uniq
          into = into.to_sym
          validate_auditable!(fields, into: into, actor: actor, max_entries: max_entries, max_value_length: max_value_length)

          self.auditable_fields = fields
          self.auditable_into = into
          # UNSET (option omitted) is normalised away here, so the public
          # auditable_actor reader never hands out the sentinel.
          self.auditable_actor_set = !actor.equal?(UNSET)
          self.auditable_actor = actor.equal?(UNSET) ? nil : actor
          self.auditable_max_entries = max_entries
          self.auditable_max_value_length = max_value_length
          ensure_columns!(LABEL, into, *fields, types: { into => :text })
          auditable_guard_encryptable!(fields)
        end

        private

        # Mirror of Encryptable's macro-time guard, covering the reverse
        # declaration order (auditable_by declared AFTER encryptable) —
        # auditing an encrypted field would persist decrypted plaintext.
        def auditable_guard_encryptable!(fields)
          return unless respond_to?(:encryptable_rules)

          overlap = fields.map(&:to_sym) & encryptable_rules.keys
          return if overlap.empty?

          raise ArgumentError,
                "#{LABEL}: #{overlap.map { |f| ":#{f}" }.join(', ')} declared with both Encryptable and " \
                "Auditable; auditing would persist decrypted plaintext. Remove them from auditable_by."
        end

        def validate_auditable!(fields, into:, actor:, max_entries:, max_value_length:)
          raise ArgumentError, "#{LABEL}: auditable_by requires at least one field" if fields.empty?
          raise ArgumentError, "#{LABEL}: cannot track the audit column ':#{into}' itself" if fields.include?(into)
          raise ArgumentError, "#{LABEL}: max_entries must be a positive Integer or nil" unless positive_integer_or_nil?(max_entries)
          unless positive_integer_or_nil?(max_value_length)
            raise ArgumentError, "#{LABEL}: max_value_length must be a positive Integer or nil"
          end
          return if auditable_valid_actor?(actor)

          raise ArgumentError,
                "#{LABEL}: actor must be callable (respond to #call), a Symbol naming a record method, nil or false"
        end

        def auditable_valid_actor?(actor)
          actor.equal?(UNSET) || actor.nil? || actor == false || actor.is_a?(Symbol) || actor.respond_to?(:call)
        end

        def positive_integer_or_nil?(value)
          value.nil? || (value.is_a?(Integer) && value.positive?)
        end
      end

      # ---- instance methods ----

      # Decoded audit entries, oldest first. [] for blank/corrupt columns.
      # Memoized per raw column value (rendering "last changed" for five fields
      # used to decode the whole trail five times); the returned Array is a
      # fresh copy each call, but the entry Hashes are shared with the memo —
      # treat them as read-only. (Never with the column value itself, so
      # editing one can't rewrite the stored history.)
      def audit_trail
        raw = Support::NativeJson.reread(self, self.class.auditable_into, self[self.class.auditable_into])
        cached = @_auditable_trail
        return cached[1].dup if cached && cached[0] == raw

        decoded = auditable_decode(raw)
        @_auditable_trail = [raw.deep_dup, decoded] unless frozen? # a copy: an in-place edit of the column String must miss
        decoded.dup
      end

      # The most recent entry recorded for `field`, or nil.
      def last_change_for(field)
        name = field.to_s
        audit_trail.reverse_each.find { |entry| entry["field"] == name }
      end

      # Entries recorded at or after `time`, oldest first. Entries whose "at"
      # is missing or unparseable are excluded. "at" carries microseconds
      # (after 1.29.0), so two edits in the same second are told apart. An
      # entry written by 1.29.0 or earlier has second precision — it only says
      # "during that second" — so it is compared against `time` truncated to
      # the second rather than silently dropped by a sub-second cutoff.
      # A Date means midnight in Time.zone and a zone-less String is read in
      # Time.zone, as a datetime column casts them — not in the server's
      # system zone, where Date#to_time / String#to_time put them.
      def audited_changes_since(time)
        cutoff = auditable_cutoff(time)
        whole_second = Time.at(cutoff.to_i).utc
        audit_trail.select do |entry|
          raw = entry["at"]
          at = auditable_parse_time(raw)
          next false unless at

          at >= (auditable_fractional_stamp?(raw) ? cutoff : whole_second)
        end
      end

      # Wipe the trail with a single UPDATE. Deliberately uses update_column so
      # clearing can never itself be captured or run other callbacks/validations.
      def clear_audit_trail!
        raise ArgumentError, "#{LABEL}: clear_audit_trail! cannot be called on a new record" if new_record?

        update_column(self.class.auditable_into, nil)
      end

      private

      # Support::WriteBoundary consumer, run after every before_* callback (and
      # after Encryptable's blind-index refresh): the entries describe the
      # values actually written — a tracked column the app's own later
      # callback rewrote, or one a sibling generated in before_create (a
      # Sequenceable number, a Tokenizable/Hashable value, a slug built from
      # one). A save a callback aborts never gets here. Returns the audit
      # column, for the boundary to add to the written column list.
      def auditable_before_write(_create)
        auditable_capture_changes
        [self.class.auditable_into]
      end

      # Appends one entry per changed tracked field so the audit column rides
      # the same INSERT/UPDATE statement.
      def auditable_capture_changes
        fields = self.class.auditable_fields
        return if fields.blank?
        return unless auditable_any_tracked_change?(fields)

        tracked = auditable_tracked_changes(fields)
        return if tracked.empty?

        entries = auditable_persisted_trail + auditable_build_entries(tracked)
        max = self.class.auditable_max_entries
        entries = entries.last(max) if max
        self[self.class.auditable_into] = auditable_encode(entries)
      end

      def auditable_tracked_changes(fields)
        pending = respond_to?(:changes_to_save) ? changes_to_save : changes
        pending.slice(*fields.map(&:to_s))
      end

      def auditable_encode(entries)
        auditable_native_column? ? entries : JSON.generate(entries)
      end

      # A native json/jsonb column (or one the host app `serialize`d, or an
      # `attribute :x, :json` override) encodes the value itself, so it is
      # handed the Array: assigning the generated String stored a JSON string
      # scalar wrapping the encoded trail. The one detection Models::Storable
      # shares (Support::NativeJson).
      def auditable_native_column?
        Support::NativeJson.column?(self.class, self.class.auditable_into)
      end

      # Cheap pre-check before materializing the full changes hash — most saves
      # don't touch a tracked field. (Rails < 5.1 lacks the predicate; fall
      # through to the full hash there.)
      def auditable_any_tracked_change?(fields)
        return true unless respond_to?(:will_save_change_to_attribute?)

        fields.any? { |f| will_save_change_to_attribute?(f) }
      end

      # Base the new trail on the PERSISTED column value, not the in-memory
      # attribute: an aborted save leaves the in-memory column holding the
      # entry it appended, and reading it back on retry would duplicate the
      # change. (attribute_in_database is Rails 5.1+; fall back for 5.0.)
      def auditable_persisted_trail
        into = self.class.auditable_into
        # A partial `select` that left the audit column out has no stored value to
        # read (Rails' uninitialized sentinel decodes to []): read it from the row.
        # So does a rolled-back save of such a record: the column now holds our
        # assigned entry, but its ORIGINAL is still the never-loaded sentinel.
        if !has_attribute?(into) || (persisted? && attribute_was(into.to_s).equal?(AUDIT_UNLOADED))
          return auditable_decode(auditable_stored_trail_from_row(into))
        end

        raw = respond_to?(:attribute_in_database) ? attribute_in_database(into.to_s) : self[into]
        auditable_decode(Support::NativeJson.reread(self, into, raw))
      end

      def auditable_stored_trail_from_row(into)
        self.class.base_class.unscoped.where(Support::PrimaryKey.condition(self.class, id_in_database)).pick(into)
      end

      # Microsecond precision: at second precision two saves within the same
      # second were indistinguishable to audited_changes_since.
      def auditable_build_entries(tracked)
        at = Time.now.utc.iso8601(6)
        by = auditable_resolve_actor
        tracked.map do |field, (from, to)|
          entry = { "field" => field, "from" => auditable_entry_value(from), "to" => auditable_entry_value(to), "at" => at }
          entry["by"] = by unless by.nil?
          entry
        end
      end

      # The model's actor: wins whenever it was passed at all — including an
      # explicit nil/false, which means "never record who". Only a model that
      # declared none takes the gem-wide fallback, read per save so an
      # initializer running after the class loads still applies.
      def auditable_resolve_actor
        actor = self.class.auditable_actor_set ? self.class.auditable_actor : ConcernsOnRails.config.audit_actor
        return nil unless actor

        auditable_json_value(auditable_actor_value(actor))
      end

      # A Symbol names a method on the record; every callable goes through
      # Support::Callable.invoke: a lambda with no required parameter (and a
      # block) is instance_exec'd on the record (globals and its own
      # attributes in scope), a `->(record) { ... }` lambda, a symbol proc or a
      # callable object taking an argument is called WITH the record, and a
      # zero-argument callable object is #call'd bare. Every Proc used to be
      # instance_exec'd, so the `->(record)` lambda the macro accepted raised
      # ArgumentError on every save.
      def auditable_actor_value(actor)
        return auditable_actor_send(actor) if actor.is_a?(Symbol)

        ConcernsOnRails::Support::Callable.invoke(self, actor)
      end

      # Resolve-time guard: a Symbol naming no method would otherwise raise a
      # bare NoMethodError from inside before_save, aborting the transaction.
      def auditable_actor_send(actor)
        raise ArgumentError, "#{LABEL}: actor :#{actor} is not a method on #{self.class}" unless respond_to?(actor, true)

        send(actor)
      end

      # from/to pipeline: JSON coercion, then opt-in truncation.
      def auditable_entry_value(value)
        limit = self.class.auditable_max_value_length
        # A String/Symbol is truncated inside auditable_string_value, on its raw
        # bytes when it is encoded as base64 (cutting the encoded text would
        # destroy the marker and the padding).
        return auditable_string_value(value.to_s, limit) if value.is_a?(String) || value.is_a?(Symbol)

        auditable_truncate(auditable_json_value(value))
      end

      # Keep the first max_value_length characters and mark the cut with "…".
      # Only String values are truncated — numbers, booleans, arrays pass through.
      def auditable_truncate(value)
        limit = self.class.auditable_max_value_length
        return value unless limit && value.is_a?(String) && value.length > limit

        "#{value[0, limit]}…"
      end

      # Coerce a Ruby value to a JSON-safe primitive. Times → ISO8601 UTC,
      # BigDecimal → plain numeric string (precision-safe), Symbol → String.
      # TimeWithZone is caught by `when Time` (it masquerades via #is_a?).
      def auditable_json_value(value)
        case value
        when nil, true, false, Integer then value
        when String, Symbol then auditable_string_value(value.to_s)
        when Float then auditable_float_value(value)
        when BigDecimal then value.to_s("F")
        # A UTC copy. The value is the record's own attribute (often the
        # caller's Time), and Time#utc would convert it in place and raise
        # FrozenError on a frozen one.
        when Time, DateTime then ConcernsOnRails::Support::TimeValue.utc(value).iso8601
        when Date then value.iso8601
        else auditable_scrub(value.as_json)
        end
      end

      # as_json leaves a String inside an Array/Hash as it is, so a non-UTF-8 one
      # nested in a value would still make JSON.generate raise.
      def auditable_scrub(value)
        case value
        when Array then value.map { |item| auditable_scrub(item) }
        when Hash then value.transform_values { |item| auditable_scrub(item) }
        when String then auditable_string_value(value)
        else value
        end
      end

      # JSON.generate raises on a String that is not valid UTF-8 (a binary
      # digest/blob), failing every save that changes it. Binary text that IS
      # valid UTF-8 (a blob column holding "café") is tagged UTF-8 — json 3 also
      # rejects it as ASCII-8BIT. Anything else is stored as "base64:<strict
      # Base64 of the bytes>"; `limit` (max_value_length) then keeps the first N
      # BYTES, encoded, plus a trailing "…" outside the payload. A real String
      # starting with "base64:" is indistinguishable from it.
      def auditable_string_value(value, limit = nil)
        text = value.encoding == Encoding::BINARY ? value.dup.force_encoding(Encoding::UTF_8) : value
        return limit ? auditable_truncate(text) : text if text.valid_encoding?

        bytes = value.b
        cut = limit && bytes.bytesize > limit
        "base64:#{[cut ? bytes.byteslice(0, limit) : bytes].pack('m0')}#{'…' if cut}"
      end

      # JSON.generate raises on non-finite floats — store NaN/Infinity as strings.
      def auditable_float_value(value)
        value.finite? ? value : value.to_s
      end

      def auditable_parse_time(raw)
        Time.iso8601(raw.to_s)
      rescue ArgumentError, TypeError
        nil
      end

      # audited_changes_since's argument as an instant in Time.zone. A String
      # must name a date the way the verbs' time arguments must
      # (TimeValue.names_year?): String#to_time read "junk" as June 1st.
      def auditable_cutoff(time)
        time_value = ConcernsOnRails::Support::TimeValue
        cutoff = time_value.names_year?(time) ? time_value.cast(time, zone_aware: true) : nil
        return cutoff if time_value.temporal?(cutoff)

        raise ArgumentError,
              "#{LABEL}: #{time.inspect} cannot be parsed as a time — pass a Time, a Date or a parseable String"
      end

      # "…T12:00:00.123456Z" vs an older (<= 1.29.0) "…T12:00:00Z".
      def auditable_fractional_stamp?(raw)
        raw.to_s.match?(/T\d{2}:\d{2}:\d{2}\.\d/)
      end

      # Tolerant decode: blank, invalid JSON or non-array payloads become [].
      # A native json column hands back the already-decoded Array (JSON.parse
      # on it raised TypeError, failing every tracked save); a String is the
      # text-column form — or a trail an earlier version stored in a json
      # column as a JSON string scalar, which decodes back to that String.
      # The json column's entries are the attribute value's OWN Hashes, so
      # they are deep-copied: `audit_trail.first["to"] = "forged"` would
      # otherwise be an in-place change the next (even untracked) save
      # persisted, rewriting history. (JSON.parse's output is already
      # detached from the attribute.)
      def auditable_decode(raw)
        return raw.grep(Hash).map(&:deep_dup) if raw.is_a?(Array)
        return [] unless raw.is_a?(String)

        # Blank or invalid-UTF-8 text raises ParserError (a `strip` guard here
        # raised ArgumentError on invalid bytes). Last duplicate key wins, as
        # json 2.x did; json >= 3 raises on one, which read the whole trail as [].
        parsed = JSON.parse(raw, allow_duplicate_key: true)
        parsed.is_a?(Array) ? parsed.grep(Hash) : []
      rescue JSON::ParserError
        []
      end
    end
  end
end
