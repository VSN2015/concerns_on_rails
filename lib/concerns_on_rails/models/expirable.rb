require "active_support/concern"
require "concerns_on_rails/support/column_guard"
require "concerns_on_rails/support/time_value"
require "concerns_on_rails/support/affix"
require "concerns_on_rails/support/batch_ops"
require "concerns_on_rails/support/hooked_write"
require "concerns_on_rails/support/locking"

module ConcernsOnRails
  module Models
    module Expirable
      extend ActiveSupport::Concern

      DEFAULT_FIELD = :expires_at

      included do
        class_attribute :expirable_field, instance_accessor: false, default: DEFAULT_FIELD
        class_attribute :expirable_scope_names, instance_accessor: false,
                                                default: { active: :active, expired: :expired,
                                                           expiring_within: :expiring_within }.freeze
        ConcernsOnRails::Support::Affix.refuse_stateable_names!(
          self, Expirable.public_instance_methods(false), kind: :instance, label: "ConcernsOnRails::Models::Expirable"
        )
      end

      class_methods do # rubocop:disable Metrics/BlockLength
        include ConcernsOnRails::Support::ColumnGuard

        # Configure the expiry column.
        # Example:
        #   expirable_by                  # uses :expires_at
        #   expirable_by :valid_until
        def expirable_by(field = DEFAULT_FIELD, prefix: nil, suffix: nil)
          self.expirable_field = field.to_sym
          ensure_columns!("ConcernsOnRails::Models::Expirable", expirable_field, types: :datetime)
          define_expirable_scopes(prefix, suffix)
        end

        # Expire every currently-active record in the relation whose expiry
        # is still later than `time` (or unset). Returns the Integer count of
        # rows written. A single UPDATE unless the model overrode `expire!`
        # or a lifecycle hook (before_expire / after_expire), or declares
        # validations (see Support::BatchOps.fast_path?) — then it streams
        # per record so the hooks run.
        #
        # Expiring never pushes an expiry LATER: with a future `time`
        # (`expire_all(1.hour.from_now)`, "everything expires within the
        # hour") a row already due to expire before then keeps its earlier
        # expiry. It used to be written `time` like every other live row, so
        # a mass revocation extended the credentials it meant to cut short.
        # For `time <= now` the extra condition selects nothing new: every
        # live row expires after now.
        def expire_all(time = Time.zone.now)
          time = expirable_cast_time(time)
          column = arel_table[expirable_field]
          active = expirable_live_relation.where(column.eq(nil).or(column.gt(time)))
          if expirable_batch_fast_path?
            return active.update_all(
              ConcernsOnRails::Support::BatchOps.with_timestamps(self, expirable_field => time)
            )
          end

          ConcernsOnRails::Support::BatchOps.run(
            active,
            label: "ConcernsOnRails::Models::Expirable",
            message: "failed to expire record"
          ) { |record| record.expire!(time) }
        end

        # The expiry time `expire!` / `expire_all` will write. nil or blank
        # (false, "", [] included) means now — the verbs' own default. Anything
        # else is cast through the column's attribute type, and a value that
        # casts to nothing raises BEFORE any hook runs: the write used to go
        # ahead, AR stored nil, and the record "expired" to never-expires.
        # The same check guards every verb that takes a time
        # (Support::TimeValue.cast_argument!).
        # (Internal: public only so the instance verbs can reach it.)
        def expirable_cast_time(time)
          # A blank means now, cast through the column like any given time: on a
          # date column that is today's Date, never the raw TimeWithZone (which
          # compares against a Date at UTC midnight).
          time = Time.zone.now if time.blank?

          ConcernsOnRails::Support::TimeValue.cast_argument!(
            self, expirable_field, time,
            label: "ConcernsOnRails::Models::Expirable", accepts: "a Time, a parseable String, or nil for now"
          )
        end

        private

        # The rows expire_all targets — not expired now — built inline, never
        # through the public `.active` scope: Activatable and SoftDeletable
        # define `.active` too, and the concern declared last owns it, so
        # with Activatable after Expirable expire_all iterated `active =
        # TRUE` rows, overwrote long-past expiries and skipped live rows
        # whose flag was off.
        def expirable_live_relation
          column = arel_table[expirable_field]
          all.where(column.eq(nil).or(column.gt(Time.zone.now)))
        end

        # Whether the single-UPDATE fast path is safe — the whole decision
        # (bang method and hooks unoverridden AND the model declares no
        # validations, plus why) lives in Support::BatchOps.fast_path?.
        def expirable_batch_fast_path?
          ConcernsOnRails::Support::BatchOps.fast_path?(self, ConcernsOnRails::Models::Expirable,
                                                        :expire!, :before_expire, :after_expire,
                                                        writes: [expirable_field])
        end

        # Scopes live here (not in `included do`) so their names can be affixed —
        # letting Expirable's `.active`/`.expired` coexist with the same-named
        # scopes from SoftDeletable / Activatable on a single model.
        def define_expirable_scopes(prefix, suffix)
          prefix = ConcernsOnRails::Support::Affix.normalize(prefix, default: expirable_field)
          suffix = ConcernsOnRails::Support::Affix.normalize(suffix, default: expirable_field)
          names = %i[active expired expiring_within].to_h do |base|
            [base, ConcernsOnRails::Support::Affix.name(base, prefix: prefix, suffix: suffix)]
          end.freeze
          ConcernsOnRails::Support::Affix.refuse_sibling_names!(
            self, label: "ConcernsOnRails::Models::Expirable", scopes: names.values,
                  predicates: %i[active expired], prefix: prefix, suffix: suffix
          )
          self.expirable_scope_names = names
          ConcernsOnRails::Support::Affix.refuse_stateable_names!(self, expirable_scope_names.values, kind: :scope, label: "ConcernsOnRails::Models::Expirable")

          scope expirable_scope_names[:active], lambda {
            column = arel_table[expirable_field]
            where(column.eq(nil).or(column.gt(Time.zone.now)))
          }
          scope expirable_scope_names[:expired], lambda {
            where(arel_table[expirable_field].lteq(Time.zone.now))
          }
          scope expirable_scope_names[:expiring_within], lambda { |duration|
            column = arel_table[expirable_field]
            now = Time.zone.now
            where(column.gt(now)).where(column.lteq(now + duration))
          }

          # The affix covers the predicates too: Activatable (`active?`) and
          # Schedulable (`expired?`) define the same plain names, and the
          # concern included last wins them.
          ConcernsOnRails::Support::Affix.define_predicates(
            self, { active: :expirable_live?, expired: :expirable_expired? },
            prefix: prefix, suffix: suffix, label: "ConcernsOnRails::Models::Expirable"
          )
        end
      end

      # Plain names kept for compatibility, delegating as they always have
      # (`active?` is `!expired?`, so overriding `expired?` moves both). On a
      # model that also includes Activatable or Schedulable, the concern
      # included LAST owns these; configure `prefix:`/`suffix:` and use the
      # affixed predicates (`term_active?`, `term_expired?`), which always
      # give Expirable's own answer.
      def active?
        !expired?
      end

      # nil means never expires; equal-to-now is treated as expired (exclusive boundary).
      def expired?
        expirable_expired?
      end

      # Lifecycle hooks — override in the model. Fired when a write actually
      # expires the record, i.e. `expire!` with a past-or-now time (and so by
      # `expire_all`). A FUTURE time only schedules expiry, so it fires
      # nothing — same as `extend_expiry!` (a renewal) or `clear_expiry!`.
      # Otherwise `after_expire { account.downgrade! }` paired with
      # `trial.expire_in!(14.days)` would downgrade the account immediately.
      # Overriding either hook moves `expire_all` to the per-record path.
      def before_expire; end
      def after_expire; end

      # Write the expiry (default: now, i.e. expire immediately; nil or blank
      # also means now, and an unparseable value raises ArgumentError before
      # any hook runs). The hooks and the write share one savepoint
      # (Support::HookedWrite): a raising after_expire — or one vetoing with
      # ActiveRecord::Rollback, even inside a caller's transaction or
      # expire_all — rolls the expiry back and returns false. A failed write
      # (validation) returns false, skips after_expire, and rolls back
      # before_expire's own side effects.
      #
      # An expiry is only ever brought FORWARD: when the record's saved
      # expiry is already at or before `time`, this returns true and writes
      # nothing, firing no hook — the same rows expire_all skips. It used to
      # rewrite an already-expired record's expiry to now (later) and fire
      # after_expire again on every call. To set a later expiry, use
      # expire_in! (an absolute lifetime) or extend_expiry!. A no-op that
      # finds OTHER pending changes saves them (no expiry write, no hook)
      # rather than dropping them: `token.note = "revoked"; token.expire!`
      # on an expired token still stores the note.
      def expire!(time = Time.zone.now)
        time = self.class.expirable_cast_time(time)
        return expirable_settle if expirable_expires_by?(time)

        expirable_write_expiry(time)
      end

      # Set an absolute lifetime from now — `token.expire_in!(15.minutes)` —
      # whatever the current expiry (unlike expire!, which never pushes an
      # expiry later). A positive duration schedules expiry and fires no
      # hooks; zero or less expires the record now, with the hooks.
      def expire_in!(duration)
        expirable_check_duration!(duration, "expire_in!", "a duration")

        expirable_write_expiry(self.class.expirable_cast_time(Time.zone.now + duration))
      end

      # Make the record never expire (nil expiry). No hooks: nothing expired.
      def clear_expiry!
        update(self.class.expirable_field => nil)
      end

      # Push expiry forward by `by:`. If the record has no expiry yet, or has
      # already expired, the new expiry is `now + by`. Otherwise it's added to
      # the existing expiry.
      #
      # "Existing" is the STORED expiry, read under a row lock (SELECT ...
      # FOR UPDATE of that column, no reload) in the transaction the write
      # joins — not this instance's copy of it. The extension is relative, and
      # computing it from the copy lost one of two concurrent renewals (both
      # workers read the old expiry, both wrote old + 30 days). An expiry
      # assigned but not yet saved is an explicit edit, not a stale read, so it
      # is extended as assigned; a new record has no row and extends its own.
      # Other unsaved changes are saved with it, as `update` always has.
      def extend_expiry!(by:)
        expirable_check_duration!(by, "extend_expiry!", "a duration (by:)")
        # A renewal only moves the expiry later; a non-positive one could expire a live record without the hooks.
        raise ArgumentError, "ConcernsOnRails::Models::Expirable: extend_expiry! takes a positive duration (by:), got #{by.inspect}" unless by.to_f.positive?

        field = self.class.expirable_field
        if new_record? || will_save_change_to_attribute?(field)
          return update(field => expiry_extended(expiry_extension_base(self[field]), by))
        end

        ConcernsOnRails::Support::Locking.with_row_lock(self, field) do |row|
          update(field => expiry_extended(expiry_extension_base(row ? row[field.to_s] : self[field]), by))
        end
      end

      # Returns an ActiveSupport::Duration of how long until expiry, or nil
      # when there's no expiry set, or 0.seconds when already expired. "Already
      # expired" is `expired?`'s own answer, and on a `date` column the expiry
      # instant is the start of that day in Time.zone (the moment `expired?`
      # turns true), so the time left is measured to it.
      def time_until_expiry
        value = self[self.class.expirable_field]
        return nil if value.nil?
        return 0.seconds if expirable_expired?

        # Clamped: an expiry falling between `expired?`'s clock read and this
        # one must never give a negative Duration.
        [value.in_time_zone - Time.zone.now, 0].max.seconds
      end

      # A lifetime is an ActiveSupport::Duration or a Numeric number of seconds;
      # anything else (nil from an absent param included) raises the concern's
      # ArgumentError before any hook or write.
      def expirable_check_duration!(value, verb, what)
        return if (value.is_a?(ActiveSupport::Duration) || value.is_a?(Numeric)) && !(value.is_a?(Float) && !value.finite?)

        raise ArgumentError,
              "ConcernsOnRails::Models::Expirable: #{verb} takes #{what} " \
              "(e.g. 15.minutes), got #{value.class}"
      end

      # Whether the saved expiry already falls at or before `time`, so
      # expire!(time) has nothing to do. Only a saved value counts: an expiry
      # assigned but not yet saved (or a new record's) is written as asked.
      def expirable_expires_by?(time)
        field = self.class.expirable_field
        return false if new_record? || will_save_change_to_attribute?(field)

        value = self[field]
        !value.nil? && value <= time
      end

      # expire!'s no-op answer: true, or the `save` result when the record
      # carries other pending changes (the expiry itself is never among them).
      def expirable_settle
        has_changes_to_save? ? save : true
      end

      # The write behind expire! and expire_in!. Hooks fire only when the
      # time is not in the future: a future time schedules, it doesn't expire.
      # "Future" is judged against the predicates' own bound
      # (Support::TimeValue.predicate_bound — today in Time.zone on a date
      # column), so the hooks fire exactly when the written value makes the
      # record `expired?`; never through Date#to_time, which reads the
      # process zone.
      def expirable_write_expiry(time)
        field = self.class.expirable_field
        bound = ConcernsOnRails::Support::TimeValue.predicate_bound(self.class, field, Time.zone.now)
        hooks = time > bound ? {} : { before: :before_expire, after: :after_expire }
        ConcernsOnRails::Support::HookedWrite.run(self, **hooks) do
          update(field => time)
        end
      end

      # Internal helper for extend_expiry! — not part of the public API
      # (postfix private: the keyword form trips RuboCop's scope analysis
      # against the `private` inside the class_methods block).
      def expiry_extension_base(value)
        now = Time.zone.now
        # Same bound as expired?: a date column compares against today in Time.zone.
        bound = ConcernsOnRails::Support::TimeValue.predicate_bound(self.class, self.class.expirable_field, now)
        value.nil? || value <= bound ? now : value
      end

      # base + by. A bare Numeric is SECONDS, but Date#+ adds DAYS, and
      # `by.seconds` on a Date base lands on 23:00 the day before on a DST
      # fall-back day (a 25-hour day) — so a Date base takes whole calendar days
      # plus the remainder. A Time base adds seconds as ever.
      def expiry_extended(base, by)
        return base + by unless by.is_a?(Numeric) && base.is_a?(Date) && !base.is_a?(DateTime)

        days, rest = by.divmod(86_400)
        base + (ActiveSupport::Duration.days(days) + ActiveSupport::Duration.seconds(rest))
      end

      # The unaffixed checks behind the public predicates. Internal logic and
      # the affixed predicates call these, never `active?` / `expired?`,
      # which a sibling concern may own.
      # On a date column the instant is cast through its type, as the `.expired`
      # scope's bind is, so a date column compares against today in
      # Time.zone (Support::TimeValue.predicate_bound).
      def expirable_expired?
        field = self.class.expirable_field
        value = self[field]
        return false if value.nil?

        value <= ConcernsOnRails::Support::TimeValue.predicate_bound(self.class, field, Time.zone.now)
      end

      def expirable_live?
        !expirable_expired?
      end

      private :expiry_extension_base, :expiry_extended, :expirable_expired?, :expirable_live?,
              :expirable_expires_by?, :expirable_write_expiry, :expirable_settle, :expirable_check_duration!
    end
  end
end
