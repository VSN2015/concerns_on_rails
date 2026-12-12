require "active_support/concern"
require "digest"
require "concerns_on_rails/support/column_guard"
require "concerns_on_rails/support/address_data"
require "concerns_on_rails/support/transform_backstop"

module ConcernsOnRails
  module Models
    # Declarative normalization + format validation for a postal address spread
    # across several columns. One macro wires up whitespace cleanup, postal-code
    # and ISO country-code checks, required-part presence, and a `full_address`
    # helper — no external geocoding service required.
    #
    #   class Location < ApplicationRecord
    #     include ConcernsOnRails::Addressable
    #
    #     addressable_by                      # standard line1/line2/city/state/postal_code/country columns
    #     # addressable_by line1: :street, postal_code: :zip, country: :country_code,
    #     #                required: %i[line1 city postal_code], default_country: "GB",
    #     #                validate_state: true, verify_with: ->(rec) { Usps.verify(rec) },
    #     #                lengths: { line1: 100, postal_code: 5..10 }, allow_blank: %i[state],
    #     #                normalize_country: true,  # "Canada"/"CAN" -> "CA"
    #     #                if: :on_addresses?        # Rails-style condition gating the validations
    #   end
    #
    # Scope is *format/structure* only — it checks shape, not real-world
    # deliverability. Layer a real verifier on via `verify_with:`. Relates to
    # the per-field Normalizable concern.
    module Addressable
      extend ActiveSupport::Concern

      # Canonical address part => default column name.
      DEFAULT_FIELDS = {
        line1: :line1, line2: :line2, city: :city,
        state: :state, postal_code: :postal_code, country: :country
      }.freeze

      # Parts required by default (each must map to an existing column).
      DEFAULT_REQUIRED = %i[line1 city postal_code country].freeze

      # Prefix for the ArgumentErrors raised during configuration.
      LABEL = "ConcernsOnRails::Models::Addressable".freeze

      included do
        # The resolved part => column map is read through `addressable_fields`
        # (below), which resolves a mapping deferred while the schema was
        # unreachable at declaration time.
        class_attribute :addressable_field_map, instance_accessor: false, default: {}.freeze
        class_attribute :addressable_pending_mapping, instance_accessor: false, default: nil
        class_attribute :addressable_required, instance_accessor: false, default: [].freeze
        class_attribute :addressable_default_country, instance_accessor: false, default: "US"
        class_attribute :addressable_validate_state, instance_accessor: false, default: false
        class_attribute :addressable_verifier, instance_accessor: false, default: nil
        class_attribute :addressable_lengths, instance_accessor: false, default: {}
        class_attribute :addressable_allow_blank, instance_accessor: false, default: [].freeze
        class_attribute :addressable_normalize_country, instance_accessor: false, default: false
        class_attribute :addressable_validation_registered, instance_accessor: false, default: false
        # { if: ..., unless: ... } from the most recent addressable_by on this class.
        class_attribute :addressable_validation_condition, instance_accessor: false, default: {}.freeze
        class_attribute :addressable_fingerprint_column, instance_accessor: false, default: nil

        # `validate :validate_address` is registered by `addressable_by` (not here) so it can
        # carry the optional if:/unless: condition. Normalization always runs.
        before_validation :normalize_address
        after_validation :addressable_record_validated
        # Backstop for the saves that skip validation — update_attribute,
        # save(validate: false) — which otherwise stored the raw parts. Run
        # by the shared PREPENDED dispatcher (Support::TransformBackstop) in
        # before_validation order, so it runs ahead of the fingerprint stamp
        # below and any sibling's earlier before_save.
        ConcernsOnRails::Support::TransformBackstop.install(self, :addressable_normalize_unvalidated)
        # Stamping is its OWN callback, not a tail call inside normalize_address:
        # a sibling concern's later before_validation (Normalizable, say) can
        # still rewrite a mapped column, and a fingerprint computed before that
        # would disagree with `address_fingerprint` -- leaving `with_address`
        # unable to find the record itself. A PREPENDED validate callback runs
        # after every before_validation yet ahead of the app's own validations,
        # so a dedupe check (`validates :address_fingerprint, uniqueness:
        # true`) sees the digest of the address being saved, not nil or the
        # stored one. before_save re-stamps for `save(validate: false)` and for
        # a column changed after validation.
        validate :stamp_address_fingerprint, prepend: true
        before_save :stamp_address_fingerprint
      end

      # Defined as a real module (not `class_methods do`) so the public macro and
      # its private helpers share one `private` and aren't constrained by
      # Metrics/BlockLength. ActiveSupport::Concern auto-extends `ClassMethods`.
      module ClassMethods
        include ConcernsOnRails::Support::ColumnGuard

        # Configure the address. Column overrides are passed as `part: :column`
        # keyword pairs; everything else tunes behavior. See the module docs.
        def addressable_by(required: DEFAULT_REQUIRED, default_country: "US",
                           validate_state: false, verify_with: nil,
                           lengths: {}, allow_blank: false, normalize_country: false, fingerprint: nil, **mapping)
          country = resolve_default_country(default_country)
          condition = extract_validation_condition!(mapping)
          overrides = normalize_address_overrides(mapping)
          self.addressable_required = Array(required).map(&:to_sym)
          self.addressable_default_country = country
          self.addressable_validate_state = validate_state
          self.addressable_verifier = verify_with
          self.addressable_lengths = resolve_lengths(lengths)
          self.addressable_allow_blank = resolve_allow_blank(allow_blank)
          self.addressable_normalize_country = normalize_country
          self.addressable_fingerprint_column = resolve_fingerprint_column(fingerprint)
          install_addressable_fields(overrides)
          register_address_validation(condition)
          define_address_changed_alias
        end

        # part => column for the columns this table actually has. Declared
        # while the schema was unreachable (db:create, an unmigrated table,
        # assets:precompile), the mapping is resolved here on first use once
        # the schema is reachable — override columns and required parts are
        # validated then, exactly as addressable_by would have — and is {}
        # (maps nothing) until it can be.
        def addressable_fields
          pending = addressable_pending_mapping
          return addressable_field_map if pending.nil? || !schema_reachable?

          install_addressable_fields(pending)
          addressable_field_map
        end

        # Records stored with the same address fingerprint as `value` (a record,
        # or a fingerprint String). Needs `fingerprint:` — the digest has to be
        # persisted to be queryable. A nil fingerprint (blank address) matches
        # nothing rather than every other blank row.
        def with_address(value)
          column = addressable_fingerprint_column
          unless column
            raise ArgumentError,
                  "#{LABEL}: with_address needs `addressable_by fingerprint:` (a column to store address_fingerprint in)"
          end

          fingerprint = value.respond_to?(:address_fingerprint) ? value.address_fingerprint : value
          fingerprint.nil? ? none : where(column => fingerprint)
        end

        private

        # `address_changed?` would override ActiveModel's generated predicate on
        # a model that also carries a plain `address` column -- the legacy-blob
        # shape apps arrive with -- silently reporting false for a real change.
        # Define it only when the name is free; `address_parts_changed?` is
        # always available.
        def define_address_changed_alias
          has_address_column = begin
            column_names.include?("address")
          rescue StandardError
            false # schema unreachable (db:create, assets:precompile) -- as ColumnGuard does
          end
          return if has_address_column

          alias_method :address_changed?, :address_parts_changed?
        end

        # The default as an ISO alpha-2 code, canonicalized like a country
        # value ("Canada" / "CAN" / " ca " -> "CA") whether or not
        # normalize_country: is on. Stored verbatim, a name or a typo made
        # every blank-country record an unknown country: permissive postal
        # rules, no state check, and a fingerprint that missed the same
        # address with the country spelled out. nil / blank: no default.
        def resolve_default_country(value)
          return nil if value.nil? || value.to_s.strip.empty?

          code = ConcernsOnRails::Support::AddressData.normalize_country_code(value.to_s).to_s.upcase
          return code if ConcernsOnRails::Support::AddressData.valid_country?(code)

          raise ArgumentError,
                "#{LABEL}: default_country must be an ISO 3166-1 alpha-2 code (or a country name / alpha-3 code " \
                "that maps to one), got #{value.inspect}"
        end

        def resolve_fingerprint_column(fingerprint)
          return nil if fingerprint.nil?

          column = fingerprint.to_sym
          ensure_columns!(LABEL, column, types: :string)
          column
        end

        def normalize_address_overrides(mapping)
          unknown = mapping.keys.map(&:to_sym) - DEFAULT_FIELDS.keys
          raise ArgumentError, "#{LABEL}: unknown address part(s): #{unknown.join(', ')}" if unknown.any?

          mapping.to_h { |part, column| [part.to_sym, column.to_sym] }.freeze
        end

        # Resolve against the live schema now, or — when ensure_columns!
        # reports it unreachable (column_names would raise) — park the
        # overrides for addressable_fields to resolve on first use.
        def install_addressable_fields(overrides)
          unless ensure_columns!(LABEL, overrides.values, types: :string)
            self.addressable_pending_mapping = overrides
            self.addressable_field_map = {}.freeze
            return
          end

          fields = DEFAULT_FIELDS.merge(overrides).select { |_part, column| column_names.include?(column.to_s) }
          ensure_required_columns!(fields)
          self.addressable_field_map = fields.freeze
          self.addressable_pending_mapping = nil
        end

        def ensure_required_columns!(fields)
          missing = addressable_required.reject { |part| fields.key?(part) }
          return if missing.empty?

          raise ArgumentError,
                "#{LABEL}: required address part(s) #{missing.join(', ')} " \
                "have no matching column (table: #{table_name})"
        end

        # Normalize the lengths: option into { part => [min, max] }, where min
        # defaults to 0 and max to Infinity so the validator needs no nil guards.
        def resolve_lengths(lengths)
          raise ArgumentError, "#{LABEL}: lengths: must be a Hash (part => Integer or Range)" unless lengths.is_a?(Hash)

          lengths.to_h do |part, bound|
            sym = part.to_sym
            raise ArgumentError, "#{LABEL}: unknown address part in lengths: #{sym}" unless DEFAULT_FIELDS.key?(sym)

            [sym, normalize_length_bound(sym, bound)]
          end
        end

        def normalize_length_bound(part, bound)
          case bound
          when Integer
            raise ArgumentError, "#{LABEL}: lengths[#{part}] must be a positive Integer" unless bound.positive?

            [0, bound]
          when Range then range_bounds(part, bound)
          else
            raise ArgumentError, "#{LABEL}: lengths[#{part}] must be an Integer or Range, got #{bound.class}"
          end
        end

        # A Range becomes [min, max] (min defaults to 0, an open end becomes
        # Infinity). Bounds must be non-negative Integers and the range must be
        # satisfiable (min <= max) — otherwise a typo would silently brick a column.
        def range_bounds(part, range)
          min = range.begin || 0
          max = range.end
          validate_range_endpoints!(part, min, max)
          max -= 1 if max && range.exclude_end?
          max ||= Float::INFINITY
          raise ArgumentError, "#{LABEL}: lengths[#{part}] range is empty or inverted (#{range})" if min > max

          [min, max]
        end

        def validate_range_endpoints!(part, min, max)
          return if min.is_a?(Integer) && !min.negative? && (max.nil? || (max.is_a?(Integer) && !max.negative?))

          raise ArgumentError, "#{LABEL}: lengths[#{part}] range must have non-negative Integer bounds"
        end

        # Normalize allow_blank: into the list of parts whose length check is skipped when blank.
        def resolve_allow_blank(allow_blank)
          case allow_blank
          when true then DEFAULT_FIELDS.keys
          when false, nil then []
          when Array
            parts = allow_blank.map(&:to_sym)
            unknown = parts - DEFAULT_FIELDS.keys
            raise ArgumentError, "#{LABEL}: unknown address part(s) in allow_blank: #{unknown.join(', ')}" if unknown.any?

            parts
          else
            raise ArgumentError, "#{LABEL}: allow_blank: must be true, false, or an Array of parts"
          end
        end

        # Pull Rails-style `if:` / `unless:` out of the keyword args (they ride in via
        # **mapping) so the remaining keys are treated as column overrides.
        def extract_validation_condition!(mapping)
          { if: mapping.delete(:if), unless: mapping.delete(:unless) }.compact
        end

        # Register `validate :validate_address` once (unconditionally) and store the
        # if:/unless: condition per class, evaluated inside the validation. Handing
        # the condition to Rails pinned the FIRST call's: the callback is registered
        # once and inherited, so a later addressable_by or a subclass could never
        # change it. The class_attribute writer keeps a subclass's condition off
        # its parent. Normalization (before_validation) is unconditional; the
        # condition only gates the validations.
        def register_address_validation(condition)
          self.addressable_validation_condition = condition.freeze
          return if addressable_validation_registered

          self.addressable_validation_registered = true
          validate :validate_address
        end
      end

      # --- Normalization (before_validation) ------------------------------------

      def normalize_address
        # column => the value this pass left it holding, so the before_save
        # backstop can tell "already normalized" from "changed since". A
        # column a previous pass of the same save cycle (`save if valid?`)
        # already normalized, still holding what validation accepted, is
        # not normalized again (Normalizable's rule).
        previous = @addressable_normalized || {}
        @addressable_normalized = {}
        addressable_each_pending_part do |part, column, value, country|
          unless previous.key?(column) && previous[column] == value
            normalized = normalize_part(part, country, value)
            self[column] = normalized unless normalized == value
            ConcernsOnRails::Support::TransformBackstop.wrote(self, column)
          end
          # A copy: an in-place mutation after validation must not look normalized.
          @addressable_normalized[column] = self[column].dup
        end
      end

      # --- Validation -----------------------------------------------------------

      def validate_address
        return unless address_validation_condition_met?

        validate_required_parts
        validate_lengths
        validate_country_code
        validate_postal_code
        validate_state_code if self.class.addressable_validate_state
        run_address_verifier if self.class.addressable_verifier && errors.empty?
      end

      # --- Public helpers -------------------------------------------------------

      # The present parts joined into a single line, in canonical order.
      def full_address(separator: ", ")
        address_lines.join(separator)
      end

      # The present parts as an ordered array (handy for multi-line rendering).
      def address_lines
        ordered_parts.filter_map { |part| self[self.class.addressable_fields[part]].presence }
      end

      # True when any configured part has a value.
      def address_present?
        ordered_parts.any? { |part| self[self.class.addressable_fields[part]].present? }
      end

      # True when every required part has a value (presence only, no format check).
      def address_complete?
        self.class.addressable_required.all? do |part|
          (column = self.class.addressable_fields[part]) && self[column].present?
        end
      end

      # `{ part => value }` for the present parts (handy for serializers / verifiers).
      def address_attributes
        self.class.addressable_fields.each_with_object({}) do |(part, column), acc|
          value = self[column]
          acc[part] = value if value.present?
        end
      end

      # SHA-256 of the normalized address — every part downcased and squished,
      # the postal code without spaces, the country resolved the way validation
      # resolves it (blank → default_country) — so rows that differ only in
      # case, whitespace, postal formatting or an omitted default country hash
      # the same. nil for a blank address (a country alone is not an address).
      def address_fingerprint
        return nil unless address_fingerprintable?

        parts = DEFAULT_FIELDS.keys.map { |part| address_fingerprint_part(part) }
        Digest::SHA256.hexdigest(parts.join("\n"))
      end

      # Equal fingerprints — never true for two blank addresses. `other` is a
      # record or a digest String, like the sibling `with_address` accepts;
      # nil or anything else is never the same address. (A bare
      # `other.address_fingerprint` turned `same_address_as?(nil)` into a
      # NoMethodError, and answering false for every non-record made a
      # digest String never match, not even the record's own.)
      def same_address_as?(other)
        theirs = other.respond_to?(:address_fingerprint) ? other.address_fingerprint : other
        return false unless theirs.is_a?(String)

        fingerprint = address_fingerprint
        !fingerprint.nil? && fingerprint == theirs
      end

      # Any mapped address column has an unsaved change. `address_changed?` is
      # the documented spelling, but a model with its own `address` column
      # already has that method from ActiveModel dirty tracking, so the macro
      # only aliases it where nothing would be shadowed.
      def address_parts_changed?
        self.class.addressable_fields.values.any? { |column| attribute_changed?(column) }
      end

      # A reload throws the unsaved state away, and the previous pass's record
      # with it: a value assigned afterwards is new work for the rules.
      def reload(*)
        @addressable_normalized = nil
        super
      end

      private

      # Re-recorded once validation is over: a later before_validation — a
      # sibling's (Normalizable's :squish) or the app's own — may rewrite a
      # column this pass handled, and what validation accepted is what the
      # save stores. Compared against the value as it stood BEFORE that
      # rewrite, the backstop ran a non-idempotent Proc a second time.
      def addressable_record_validated
        @addressable_normalized&.each_key { |column| @addressable_normalized[column] = self[column].dup }
      end

      # Normalize only what before_validation did not: a column it already
      # handled, still holding the value it produced, is skipped, so a
      # validated save stores exactly what was validated. A column assigned
      # after that validation (or never validated at all) is normalized
      # here. The record is cleared for the next save.
      def addressable_normalize_unvalidated
        normalized = @addressable_normalized || {}
        @addressable_normalized = nil
        addressable_each_pending_part do |part, column, value, country|
          next if normalized.key?(column) && normalized[column] == value

          result = normalize_part(part, country, value)
          self[column] = result unless result == value
          ConcernsOnRails::Support::TransformBackstop.wrote(self, column)
        end
      end

      # Yields each mapped String column this save should normalize, with the
      # country driving postal formatting (resolved once, from the value as
      # it stood before any part was rewritten). Persisted records: untouched
      # columns were already normalized when they were written — skipped.
      def addressable_each_pending_part
        country = addressable_normalization_country
        self.class.addressable_fields.each do |part, column|
          # A partial `select` load lacks the column: reading it would raise
          # MissingAttributeError, and there is nothing to normalize.
          next unless has_attribute?(column)

          value = self[column]
          next unless value.is_a?(String)
          next if persisted? && respond_to?(:will_save_change_to_attribute?) &&
                  !will_save_change_to_attribute?(column)

          yield part, column, value, country
        end
      end

      # resolved_country, or nil ("unknown": permissive postal formatting)
      # when a partial `select` left the mapped country column unloaded.
      def addressable_normalization_country
        column = self.class.addressable_fields[:country]
        column && !has_attribute?(column) ? nil : resolved_country
      end

      # Rails' conditional-validation semantics: every if: condition must hold
      # and no unless: condition may hold; each accepts a Symbol, Proc or Array.
      def address_validation_condition_met?
        condition = self.class.addressable_validation_condition
        Array(condition[:if]).all? { |cond| address_condition_value(cond) } &&
          Array(condition[:unless]).none? { |cond| address_condition_value(cond) }
      end

      # Symbol/String: a method on the record. Proc: instance_exec'd with the
      # arguments ActiveSupport::Callbacks gives a condition of that arity —
      # (record, nil) for arity 2, (record) for 1 / -2, none otherwise — so a
      # condition written for a stock Rails validation behaves the same here.
      # Anything else callable is called with the record.
      def address_condition_value(cond)
        case cond
        when Symbol, String then send(cond)
        when Proc then instance_exec(*address_condition_args(cond.arity), &cond)
        else cond.respond_to?(:call) ? cond.call(self) : cond
        end
      end

      def address_condition_args(arity)
        case arity
        when 2 then [self, nil]
        when 1, -2 then [self]
        else []
        end
      end

      # Something beyond the country must be present — a country alone is not
      # an address, and the default country is always "present".
      def address_fingerprintable?
        self.class.addressable_fields.any? { |part, column| part != :country && self[column].present? }
      end

      def address_fingerprint_part(part)
        column = self.class.addressable_fields[part]
        return "" unless column

        raw = self[column]
        return (resolved_country || raw).to_s.squish.downcase if part == :country

        value = raw.to_s.squish.downcase
        part == :postal_code ? value.delete(" ") : value
      end

      # Keep the fingerprint column (when configured) in step with the
      # normalized address; written only when it actually differs.
      def stamp_address_fingerprint
        column = self.class.addressable_fingerprint_column
        return unless column
        # A partial `select` load lacks a column the digest needs. Untouched
        # address columns leave the stored digest as it is; a CHANGED one with
        # the digest unrecomputable must not keep a stale digest, so it falls
        # through to the reads below and raises MissingAttributeError.
        fields = self.class.addressable_fields.values
        return unless ([column] + fields).all? { |name| has_attribute?(name) } ||
                      fields.any? { |name| has_attribute?(name) && will_save_change_to_attribute?(name) }

        fingerprint = address_fingerprint
        self[column] = fingerprint unless self[column] == fingerprint
      end

      def ordered_parts
        DEFAULT_FIELDS.keys.select { |part| self.class.addressable_fields.key?(part) }
      end

      # The country driving postal-/state-format selection:
      #   * the record's own country when it's a recognized ISO alpha-2 code
      #   * the configured default_country when the country column is absent or blank
      #   * nil ("unknown") when a country is present but unrecognized — so postal/state
      #     fall back to permissive checks instead of wrongly applying the default's rules
      def resolved_country
        column = self.class.addressable_fields[:country]
        value = column && self[column]
        # Memoized per raw country value (a copy, so an in-place edit of the
        # attribute String misses) — normalization plus the postal and
        # state validators each need it, which used to mean recomputing the
        # strip/upcase/name-mapping three times per validation cycle.
        cached = @_addressable_resolved_country
        return cached[1] if cached && cached[0] == value

        code =
          if value.blank?
            self.class.addressable_default_country
          else
            candidate = canonical_country_code(value)
            ConcernsOnRails::Support::AddressData.valid_country?(candidate) ? candidate : nil
          end
        @_addressable_resolved_country = [value.dup, code] unless frozen?
        code
      end

      # The country value as an alpha-2 candidate, applying name/alpha-3 mapping
      # when normalize_country is on so postal/state checks recognize it too.
      def canonical_country_code(value)
        return ConcernsOnRails::Support::AddressData.normalize_country_code(value).to_s.upcase if self.class.addressable_normalize_country

        value.to_s.strip.upcase
      end

      def normalize_part(part, country, value)
        squished = value.strip.squish
        case part
        when :postal_code then ConcernsOnRails::Support::AddressData.normalize_postal(country, value)
        when :country then normalize_country_part(squished)
        when :state then squished.length == 2 ? squished.upcase : squished
        else squished
        end
      end

      # With normalize_country on, map a name/alpha-3 to its alpha-2 (leaving an
      # unrecognized value untouched); otherwise just upcase a bare 2-letter code.
      def normalize_country_part(squished)
        return ConcernsOnRails::Support::AddressData.normalize_country_code(squished) if self.class.addressable_normalize_country

        squished.length == 2 ? squished.upcase : squished
      end

      def validate_required_parts
        fields = self.class.addressable_fields
        self.class.addressable_required.each do |part|
          column = fields[part]
          errors.add(column, "can't be blank") if column && self[column].blank?
        end
      end

      def validate_lengths
        self.class.addressable_lengths.each { |part, bounds| validate_length_of(part, bounds) }
      end

      # Enforce one part's [min, max] bounds. A blank value skips the check only
      # when the part is in allow_blank; otherwise the minimum is enforced on blanks
      # (independent of required:). Length is measured on the normalized value.
      def validate_length_of(part, (min, max))
        column = self.class.addressable_fields[part]
        return unless column

        value = self[column]
        return if value.blank? && self.class.addressable_allow_blank.include?(part)

        length = value.to_s.length
        errors.add(column, "is too short (minimum is #{length_phrase(min)})") if length < min
        errors.add(column, "is too long (maximum is #{length_phrase(max)})") if length > max
      end

      # "1 character" / "N characters" — mirrors Rails' pluralized length errors
      # without depending on i18n. (max is only interpolated for finite bounds.)
      def length_phrase(count)
        "#{count} #{count == 1 ? 'character' : 'characters'}"
      end

      def validate_country_code
        column = self.class.addressable_fields[:country]
        value = column && self[column]
        return unless value.is_a?(String) && value.length == 2
        return if ConcernsOnRails::Support::AddressData.valid_country?(value)

        errors.add(column, "is not a valid ISO 3166-1 country code")
      end

      def validate_postal_code
        column = self.class.addressable_fields[:postal_code]
        value = column && self[column]
        return if value.blank?

        format = ConcernsOnRails::Support::AddressData.postal_format_for(resolved_country)
        errors.add(column, "is not a valid postal code") unless value.to_s.match?(format)
      end

      def validate_state_code
        column = self.class.addressable_fields[:state]
        value = column && self[column]
        return if value.blank?
        return if ConcernsOnRails::Support::AddressData.valid_state?(resolved_country, value)

        errors.add(column, "is not a valid state/province")
      end

      def run_address_verifier
        apply_verifier_result(self.class.addressable_verifier.call(self))
      end

      def apply_verifier_result(result)
        case result
        when false then errors.add(:base, "address could not be verified")
        when String then errors.add(:base, result)
        when Array then result.each { |message| errors.add(:base, message) }
        end
      end
    end
  end
end
