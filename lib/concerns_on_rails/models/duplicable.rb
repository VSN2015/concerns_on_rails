require "active_support/concern"
require "concerns_on_rails/support/column_guard"
require "concerns_on_rails/support/association_scope"
require "concerns_on_rails/support/primary_key"

module ConcernsOnRails
  module Models
    # Concern-aware deep copy ("clone this invoice/template"). A bare
    # ActiveRecord `dup` copies identity-bearing columns — the slug, the API
    # token, the invoice number, the audit trail, even `created_at` (which AR
    # preserves on save when present) — so naive copies collide with unique
    # indexes or lie about their history. Duplicable knows its sibling
    # concerns and blanks exactly those columns, letting each concern
    # regenerate fresh values on save.
    #
    #   class Invoice < ApplicationRecord
    #     include ConcernsOnRails::Models::Duplicable
    #     include ConcernsOnRails::Models::Sequenceable
    #
    #     has_many :line_items
    #     sequenceable_by :sequence, into: :number, prefix: "INV-"
    #     duplicable_by associations: %i[line_items],
    #                   reset: %i[issued_at],
    #                   suffix: { title: " (copy)" }
    #   end
    #
    #   copy = invoice.duplicate                  # unsaved deep copy
    #   copy = invoice.duplicate!(title: "Q3")    # saved, with overrides
    #
    # What gets blanked automatically (identity, not business state):
    #   * created_at / updated_at (AR keeps a present created_at on save)
    #   * Sluggable slug — regenerated from the source field on save
    #   * Tokenizable / Hashable columns — regenerated on create
    #   * Sequenceable sequence + into: columns — next number on create
    #   * Auditable trail column — a copy inherits no history (its own
    #     creation is then audited normally, like any create)
    #   * SoftDeletable timestamp — a copy of trash is a live record
    #   * Lockable attempts (0) / locked_at (nil) — a copy starts unlocked
    #   * Sortable's acts_as_list position — on the TOP-LEVEL copy only, so
    #     acts_as_list places it per `add_new_at:` instead of inserting it at
    #     the original's slot and pushing the original down. A deep-copied
    #     child keeps its position only when its list is scoped by the copied
    #     association's foreign key (the copy then goes into the NEW parent's
    #     own list, so the copied list keeps its order — children are saved
    #     in position order); a child in any other list (another column, no
    #     scope, an opaque String scope) is blanked like the top-level copy,
    #     or it would take the original child's slot. (Sortable
    #     with `use_acts_as_list: false` has nothing to regenerate it: kept.
    #     Under `add_new_at: nil` the copy, like any new row, starts outside
    #     the list.)
    #   * counter-cache columns (0) maintained by a child — a child class's
    #     CounterCacheable rules or a native `belongs_to ..., counter_cache:`
    #     pointing at this class (found through its has_many / has_one
    #     reflections). A copy starts at zero and each child it actually
    #     carries re-increments it on save, so a deep copy counts its copied
    #     children and a shallow copy counts none. A plain (non-Duplicable)
    #     child copy gets the same zeroing for its own counters, since its
    #     children are never copied. A counter kept by a child with no
    #     has_many/has_one on this class is invisible here — list it in
    #     `reset:` (nil) or `on_duplicate`.
    # A plain (non-Duplicable) child copy gets all of the above for its OWN
    # class too — a copied child never shares a token, slug or number.
    # Business state (Publishable/Stateable/Activatable/...) is a judgment
    # call, so it is NOT auto-reset — list those columns in `reset:`.
    #
    # Associations (`associations:` allow-list, declared before the macro):
    #   * Children are read with only the gem's own hiding predicates (on the
    #     child's own table) removed (Support::AssociationScope), so a draft
    #     hidden by `publishable_by ..., default_scope: true` is copied too,
    #     while an application's own default scopes (a tenant, a
    #     discriminator on a shared table, a joined table's same-named
    #     column) still apply. A SoftDeletable child's soft-deleted rows
    #     never are — whatever its `default_scope:` setting (trash is not part
    #     of the record, and a copied child is born live). A has_one copies
    #     the child its reader returns (a hidden one only when the reader
    #     returns none). An already-loaded association keeps its in-memory
    #     edits and unsaved children.
    #   * has_many / has_one — children are deep-copied. A child whose class
    #     also includes Duplicable is copied via ITS OWN `duplicate` (own
    #     resets, own nested associations) — recursive graphs stay declarative.
    #   * has_and_belongs_to_many — the copy links to the SAME records (join
    #     rows are duplicated, the associated records are not).
    #   * has_many :through — rejected; duplicate the direct association.
    #   * belongs_to — rejected; a copy shares its parent by keeping the FK.
    #
    # `duplicate` returns an UNSAVED record with unsaved children (persisted
    # together by `duplicate!` / `save!` via autosave). Override
    # `on_duplicate(copy)` for custom tweaks — it runs last, before return.
    module Duplicable
      extend ActiveSupport::Concern

      LABEL = "ConcernsOnRails::Models::Duplicable".freeze
      SUPPORTED_MACROS = %i[has_many has_one has_and_belongs_to_many].freeze
      TIMESTAMP_COLUMNS = %w[created_at updated_at].freeze

      # Ids per refresh SELECT in duplicate! (keeps the IN list inside the
      # bind limits of older SQLite builds; still one query per class).
      REFRESH_BATCH_SIZE = 500

      included do
        class_attribute :duplicable_config, instance_accessor: false,
                                            default: { associations: [], reset: [], suffix: {} }.freeze
      end

      module ClassMethods
        include ConcernsOnRails::Support::ColumnGuard

        # Configure the copy rules. Optional — `duplicate` works with bare
        # `include` (attribute copy + the automatic identity resets).
        def duplicable_by(associations: [], reset: [], suffix: {})
          associations = Array(associations).map(&:to_sym)
          reset = Array(reset).map(&:to_sym)
          suffix = suffix.to_h { |field, text| [field.to_sym, text.to_s] }

          duplicable_validate_associations!(associations)
          ensure_columns!(LABEL, reset) unless reset.empty?
          ensure_columns!(LABEL, suffix.keys) unless suffix.empty?

          self.duplicable_config = { associations: associations, reset: reset, suffix: suffix }.freeze
        end

        private

        def duplicable_validate_associations!(names)
          names.each do |name|
            reflection = reflect_on_association(name)
            if reflection.nil?
              raise ArgumentError,
                    "#{LABEL}: no association `#{name}` — declare it before `duplicable_by` " \
                    "(the CounterCacheable convention)"
            end
            duplicable_validate_reflection!(name, reflection)
          end
        end

        def duplicable_validate_reflection!(name, reflection)
          if reflection.through_reflection
            raise ArgumentError,
                  "#{LABEL}: `#{name}` is a has_many :through association — duplicate the direct " \
                  "association instead (the through rows follow from it)"
          end
          return if SUPPORTED_MACROS.include?(reflection.macro)

          raise ArgumentError,
                "#{LABEL}: `#{name}` is a #{reflection.macro} association; only " \
                "#{SUPPORTED_MACROS.join(' / ')} can be duplicated (a copy shares its belongs_to parents)"
        end
      end

      # Override point — receives the UNSAVED copy as the last step of
      # `duplicate`, so tweaks apply before any save.
      def on_duplicate(_copy); end

      # Unsaved deep copy: attributes via `dup`, identity columns blanked,
      # `reset:` columns blanked, `suffix:` strings appended, `overrides`
      # assigned, allow-listed associations copied, then `on_duplicate`.
      #
      # `only:` / `except:` pick which of the macro's associations THIS copy
      # carries (`duplicate!(except: :line_items)`; `only: []` is a shallow
      # copy). An explicit nil counts as passed, not as absent, so
      # `only: params[:associations]` with nothing checked copies NO
      # associations rather than silently deep-copying every one. Braceless overrides arrive through **options too (Ruby 3
      # keyword rules), so `only`/`except` are reserved keys — an attribute
      # literally named that goes in a braced Hash.
      def duplicate(overrides = {}, **options)
        overrides = overrides.merge(options.except(:only, :except))
        associations = duplicable_selected_associations(options.slice(:only, :except))

        copy = dup
        duplicable_reset_attributes(copy)
        duplicable_apply_suffixes(copy)
        overrides.each { |attribute, value| copy.public_send("#{attribute}=", value) }
        Duplicable.keeping_counter_cache_columns(copy) { duplicable_copy_associations(copy, associations) }
        on_duplicate(copy)
        copy
      end

      # Persisted deep copy — the copy and its copied children save together
      # (autosave) inside one transaction. Returns the saved copy, its counter
      # columns (and lock_version) re-read from the row the children's saves
      # incremented — inside that transaction, so the row read is the one this
      # save produced and no other writer can have touched it yet. The same
      # goes for every Duplicable child copied below it (see
      # refresh_copied_records).
      def duplicate!(overrides = {}, **)
        copy = duplicate(overrides, **)
        transaction do
          copy.save!
          Duplicable.refresh_copied_records(copy)
        end
        copy
      end

      private

      # The macro's list is the ceiling: a per-call name outside it raises, so
      # a controller param can never smuggle in an unvetted association.
      def duplicable_selected_associations(selection)
        declared = self.class.duplicable_config[:associations]
        raise ArgumentError, "#{LABEL}: pass either :only or :except, not both" if selection.size > 1
        return declared if selection.empty?

        mode, names = selection.first
        chosen = duplicable_validate_selection!(Array(names).map(&:to_sym), declared)
        mode == :only ? declared & chosen : declared - chosen
      end

      def duplicable_validate_selection!(chosen, declared)
        chosen.each do |name|
          next if declared.include?(name)

          raise ArgumentError, "#{LABEL}: #{name} is not a duplicable association (declared: #{declared.join(', ')})"
        end
      end

      # The copy's own resets. Only `duplicate` calls this, so the list
      # position blanked here is the TOP-LEVEL copy's (see
      # #duplicable_child_copy for a Duplicable child's).
      def duplicable_reset_attributes(copy)
        self.class.duplicable_config[:reset].each do |column|
          copy[column] = nil if copy.class.column_names.include?(column.to_s)
        end
        Duplicable.reset_identity_columns(copy)
        Duplicable.reset_list_position(copy)
      end

      def duplicable_apply_suffixes(copy)
        self.class.duplicable_config[:suffix].each do |field, text|
          copy[field] = "#{copy[field]}#{text}" if copy[field].present?
        end
      end

      def duplicable_copy_associations(copy, associations)
        associations.each do |name|
          reflection = self.class.reflect_on_association(name)
          children = duplicable_source_records(name)
          case reflection.macro
          when :has_many
            Duplicable.in_list_order(children, reflection).each do |child|
              copy.public_send(name) << duplicable_child_copy(child, reflection)
            end
          when :has_one
            copy.public_send("#{name}=", duplicable_child_copy(children.first, reflection)) if children.first
          when :has_and_belongs_to_many
            duplicable_relink(copy, name, children)
          end
        end
      end

      # Re-link only persisted records: an unsaved one belongs to the original.
      # They are re-read from their rows in ONE query (by the key stored in the
      # database, so an unsaved key edit looks up nothing wrong) and never
      # shared: the copy's save autosaves and validates whatever it is linked
      # to, which would otherwise write the original's pending edit — or a
      # before_validation rewrite of its object — through the shared row. A row
      # deleted meanwhile is simply left out; unscoped, so rows a default scope
      # hides are found as before; the base class, so each row is its own STI type.
      def duplicable_relink(copy, name, children)
        persisted = children.reject(&:new_record?)
        copy.public_send("#{name}=", duplicable_fresh_rows(persisted))
      end

      def duplicable_fresh_rows(records)
        return [] if records.empty?

        klass = records.first.class.base_class
        keys = records.map(&:id_in_database)
        scope = klass.unscoped
        scope = if klass.primary_key.is_a?(Array)
                  keys.map { |key| scope.where(ConcernsOnRails::Support::PrimaryKey.condition(klass, key)) }.reduce(:or)
                else
                  scope.where(klass.primary_key => keys)
                end
        by_key = scope.index_by(&:id)
        keys.filter_map { |key| by_key[key] }
      end

      # The children to copy. Reading the association itself applied the
      # child model's default scopes, so a draft hidden by Publishable's
      # `default_scope: true` was silently left out of the copy; the rows
      # come from Support::AssociationScope instead (the association's own
      # conditions and the application's default scopes, minus the gem's
      # hiding predicates).
      #
      # A SoftDeletable child's trash is always left out of a has_many /
      # has_one copy — also under its `default_scope: false`, where the
      # plain-child reset would otherwise blank the stamp and hand the copy
      # the original's deleted children back as LIVE rows. A HABTM copy only
      # re-links the same records, so it keeps what the reader shows (trash
      # included exactly when the target's default scope is off).
      #
      # An unsaved owner has no rows to query (its FK is nil, which would
      # match orphans), and an already-loaded association may hold unsaved
      # edits or children: its in-memory records win over their rows. When
      # the child model hides nothing, a loaded target is already every row,
      # so it is used without the extra query.
      def duplicable_source_records(name)
        association = association(name)
        trash = duplicable_trash_column(association)
        return duplicable_live(Array.wrap(public_send(name)), trash) if new_record?
        return duplicable_live(Array.wrap(association.target), nil) if association.loaded? && !duplicable_hides_rows?(association, trash)

        rows = ConcernsOnRails::Support::AssociationScope.unfiltered(self, name)
        rows = rows.where(trash => nil) if trash
        duplicable_merge_loaded(association, rows.to_a, trash)
      end

      # The soft-delete column whose trashed rows stay out of this copy, or nil.
      def duplicable_trash_column(association)
        klass = association.klass
        return nil unless klass.respond_to?(:soft_delete_field)
        return nil if association.reflection.macro == :has_and_belongs_to_many && !klass.soft_delete_default_scope

        klass.soft_delete_field
      end

      def duplicable_hides_rows?(association, trash)
        trash || ConcernsOnRails::Support::AssociationScope.hiding_columns(association.klass).any?
      end

      # An association that is NOT loaded can still hold in-memory records in its
      # target (nested attributes pull the addressed rows in, `build` adds new
      # ones without loading the rest), so it merges the same way — but only
      # records carrying a pending edit replace their rows: an untouched target
      # record (e.g. one `create!`d earlier) may hold stale columns, the row is
      # the truth.
      #
      # A loaded has_one's (live) target wins outright; a loaded collection's
      # records replace their rows by id, and its unsaved ones are appended. A
      # loaded record marked for destruction (nested `_destroy` /
      # `mark_for_destruction`) is an in-memory removal: it stays out, and a
      # has_one whose target is marked has nothing to copy.
      def duplicable_merge_loaded(association, rows, trash)
        loaded = duplicable_in_memory(association)
        return duplicable_loaded_one(loaded, rows, trash) unless association.reflection.collection?

        by_id = loaded.reject(&:new_record?).index_by(&:id)
        # The saved stamp decides live vs trashed (like the has_one path): a row is
        # live here, so a loaded record trashed only in memory yields to its row.
        merged = rows.map do |row|
          record = by_id.fetch(row.id, row)
          trash && record[trash].present? && !record.marked_for_destruction? ? row : record
        end
        duplicable_live(merged + loaded.select(&:new_record?), trash)
      end

      # The target's records that win over their rows: all of a loaded one, only
      # the edited / new / marked ones of a partial (unloaded) one.
      def duplicable_in_memory(association)
        target = Array.wrap(association.target)
        return target if association.loaded?

        target.select { |record| record.new_record? || record.changed_for_autosave? || record.marked_for_destruction? }
      end

      def duplicable_loaded_one(loaded, rows, trash)
        return [] if loaded.any?(&:marked_for_destruction?)

        duplicable_live(loaded, trash).first(1).presence || rows.first(1)
      end

      # In-memory records minus the trashed ones (`trash` is the column, or nil)
      # and the ones marked for destruction.
      def duplicable_live(records, trash)
        records = records.reject(&:marked_for_destruction?)
        trash ? records.reject { |record| record[trash].present? } : records
      end

      # A child that is itself Duplicable copies by its OWN rules; anything
      # else gets a dup with its own class's identity columns blanked —
      # timestamps (AR preserves a present created_at on save), counters, and
      # every sibling concern's token/slug/number/trail — so a plain child
      # regenerates them on save instead of sharing a credential with the
      # original or colliding with its unique index.
      #
      # A child keeps its acts_as_list position only when its list is scoped
      # by the copied association's foreign key — the copy then lands in the
      # NEW parent's own list, so the copied children keep their order there.
      # Any other list (scoped by another column, or unscoped) is shared with
      # the original child, so the copy is blanked like a top-level copy and
      # acts_as_list appends it instead of pushing the originals down. (A
      # Duplicable child's own `duplicate` blanked it already.)
      def duplicable_child_copy(child, reflection)
        if child.class.include?(Duplicable)
          copy = child.duplicate
          return Duplicable.keeps_list_position?(copy, reflection) ? Duplicable.keep_list_position(child, copy) : copy
        end

        plain = child.dup
        Duplicable.reset_identity_columns(plain)
        Duplicable.reset_list_position(plain) unless Duplicable.keeps_list_position?(plain, reflection)
        plain
      end

      class << self
        # Blank the identity-bearing columns of `record`'s OWN class (see the
        # module docs) — the copy itself, or a plain child copy — so each
        # sibling concern regenerates them on save.
        def reset_identity_columns(record)
          klass = record.class
          auto_reset_columns(klass).each do |column|
            record[column] = nil if klass.column_names.include?(column.to_s)
          end
          record[klass.lockable_attempts_field] = 0 if concern?(klass, :Lockable)
          zero_counter_cache_columns(record)
        end

        # Blank the acts_as_list position of a TOP-LEVEL copy (see the module
        # docs): acts_as_list assigns it on create per `add_new_at:`, as for
        # any new record. Since 1.32.1 that position is a reported
        # create-time generated value (Sortable::GeneratedPosition).
        def reset_list_position(record)
          column = list_position_column(record)
          record[column] = nil if column
        end

        # Whether a deep-copied child's acts_as_list list is scoped by the
        # association's foreign key (so the copy goes into the new parent's own
        # list). acts_as_list's `scope_name` is a Symbol (already `_id`-ified),
        # an Array (columns, or Hashes of fixed values — their keys are the
        # columns) or a String: acts_as_list 0.7.x (the gemspec floor) answers
        # every scope as a String, so a bare identifier is one column name
        # ("account_id"); any other String (an array dump, SQL) is opaque and
        # never trusted to name it.
        def keeps_list_position?(record, reflection)
          return false unless list_position_column(record)

          foreign_keys = Array(reflection.foreign_key).map(&:to_s)
          list_scope_columns(record).intersect?(foreign_keys)
        end

        def list_scope_columns(record)
          case (scope = record.scope_name)
          when Symbol then [scope.to_s]
          when Array then scope.flat_map { |entry| entry.is_a?(Hash) ? entry.keys : entry }.map(&:to_s)
          when String then string_scope_columns(scope)
          else []
          end
        end

        def string_scope_columns(scope)
          scope.match?(/\A\w+\z/) ? [scope] : []
        end

        # The source children in the order acts_as_list should receive them: by
        # position (blank last), so keeping 20, 10, 30 never shifts the first
        # one on its way in (children are otherwise read in id order under
        # Sortable `default_scope: false`); reversed when the positions are
        # blanked on a list that adds new rows at the top, so the copies end
        # up in the original order.
        def in_list_order(children, reflection)
          first = children.first
          column = children.size > 1 && list_position_column(first)
          return children unless column

          ordered = by_position(children, column)
          list_adds_on_top?(first, reflection) ? ordered.reverse : ordered
        end

        def by_position(children, column)
          children.each_with_index.sort_by do |child, index|
            [child[column].nil? ? 1 : 0, child[column] || 0, index]
          end.map(&:first)
        end

        # Blanked copies of a top-adding list reach acts_as_list in reverse.
        # (acts_as_list 0.7.x answers `add_new_at` as the String "top".)
        def list_adds_on_top?(record, reflection)
          !keeps_list_position?(record, reflection) && record.send(:add_new_at).to_s == "top"
        end

        # A deep-copied Duplicable child keeps the original child's position
        # unless its own `on_duplicate` set one or its own `reset:` lists the
        # column. Returns the copy.
        def keep_list_position(child, copy)
          column = list_position_column(copy)
          return copy if column.nil? || !copy[column].nil?
          return copy if copy.class.duplicable_config[:reset].include?(column.to_sym)

          copy[column] = child[column]
          copy
        end

        # The acts_as_list position column of a Sortable record whose list is
        # kept by acts_as_list, or nil (`use_acts_as_list: false` has nothing
        # to regenerate it, so it is never blanked). Read through
        # acts_as_list's `position_column` instance reader, which every
        # supported acts_as_list version defines (`acts_as_list_options` is
        # 1.2+ only — the Rails 6.0 line resolves 1.1).
        def list_position_column(record)
          klass = record.class
          return nil unless concern?(klass, :Sortable) && klass.method_defined?(:acts_as_list_top)

          column = record.position_column.to_s
          klass.column_names.include?(column) ? column : nil
        end

        # Zero every counter-cache column on `record`'s class (see the module
        # docs): the copy's children re-increment it on save.
        def zero_counter_cache_columns(record)
          counter_cache_columns(record.class).each { |column| record[column] = 0 }
        end

        # Adding children to a has_many with no inverse (a scoped one, say)
        # makes Rails bump the OWNER's in-memory counter and clear the change.
        # The copy would then INSERT that bumped value (partial inserts off)
        # and each child's save would increment it again — 2 children, 4.
        # Put the pre-association values back so the INSERT carries them.
        def keeping_counter_cache_columns(record)
          before = counter_cache_columns(record.class).to_h { |column| [column, record[column]] }
          yield
          before.each { |column, value| record[column] = value }
        end

        # Refresh the copy and every persisted Duplicable record copied below
        # it. A child copied through its own rules is bumped exactly like the
        # root: ITS copied children's counter UPDATEs raise its row's counters
        # and lock_version, so a copy refreshed only at the top raised
        # StaleObjectError one level down. Walks the copy's in-memory
        # association targets (what `duplicate` attached — a
        # `duplicate!(only:)` that left an association out has nothing there);
        # plain children are skipped, since their own children are never
        # copied. The cost is one SELECT per CLASS in the graph, never per
        # record: the records are grouped by class first (the walk reads only
        # loaded targets) and a class with no lock or counter column is
        # skipped. The per-class column list is computed once per call.
        def refresh_copied_records(root)
          groups = {}
          collect_copied_records(root, groups)
          groups.each do |klass, records|
            columns = refreshable_columns(klass)
            refresh_columns_for(klass, records, columns) unless columns.empty?
          end
        end

        # Records per class, `record` and everything copied below it.
        def collect_copied_records(record, groups)
          (groups[record.class] ||= []) << record if record.persisted?
          return unless record.class.include?(Duplicable)

          copied_children(record).each { |child| collect_copied_records(child, groups) }
        end

        # The persisted Duplicable children `record` carries through its
        # declared has_many / has_one associations.
        def copied_children(record)
          klass = record.class
          klass.duplicable_config[:associations].flat_map do |name|
            next [] unless %i[has_many has_one].include?(klass.reflect_on_association(name)&.macro)

            Array.wrap(record.association(name).target).select { |child| child.persisted? && child.class.include?(Duplicable) }
          end
        end

        # What the save's child inserts bumped on `klass`'s rows: its counter
        # columns, and under optimistic locking the lock column — each of
        # those increments also bumped the row's lock_version, which reaches
        # the copy only when the child's belongs_to target IS the copy
        # (inverse detection); through a scoped has_many the copy was left a
        # version behind its own row and raised StaleObjectError on its next
        # save.
        def refreshable_columns(klass)
          columns = counter_cache_columns(klass)
          columns += [klass.locking_column.to_s] if klass.locking_enabled? && klass.column_names.include?(klass.locking_column.to_s)
          columns
        end

        # After the save the database holds the true counts and versions:
        # read them for ALL of `records` (one class) with one SELECT per batch
        # and mirror them into each, clearing the change. The caller reads
        # inside the transaction that created the rows, so the values are this
        # save's own.
        #
        # A composite primary key can't be matched with one `where(key => ids)`,
        # so those rows are read one record at a time (PrimaryKey.condition)
        # and keyed on the id tuple.
        def refresh_columns_for(klass, records, columns)
          rows = refreshed_rows(klass, records, columns)
          records.each do |record|
            values = rows[record.id]
            next if values.nil?

            columns.zip(values).each { |column, value| record[column] = value }
            record.send(:clear_attribute_changes, columns)
          end
        end

        def refreshed_rows(klass, records, columns)
          key = klass.primary_key
          rows = {}
          if key.is_a?(Array)
            records.each do |record|
              condition = ConcernsOnRails::Support::PrimaryKey.condition(klass, record.id)
              values = klass.unscoped.where(condition).pluck(*columns).first
              rows[record.id] = Array(values) unless values.nil?
            end
          else
            records.each_slice(REFRESH_BATCH_SIZE) do |batch|
              klass.unscoped.where(key => batch.map(&:id)).pluck(key, *columns).each do |id, *values|
                rows[id] = values
              end
            end
          end
          rows
        end

        # Columns of `klass` maintained by a child's counter — CounterCacheable
        # rules or native belongs_to counter_cache — discovered through
        # klass's own has_many / has_one reflections (through associations
        # carry no counter of their own).
        def counter_cache_columns(klass)
          columns = klass.reflect_on_all_associations.flat_map do |reflection|
            next [] unless %i[has_many has_one].include?(reflection.macro) && !reflection.options[:through]

            child = counter_cache_safe_klass(reflection)
            next [] unless child

            # A rule or counter_cache declared on an STI subclass of the child counts too.
            [child, *child.descendants].flat_map do |counting|
              counter_cacheable_columns(klass, counting) + native_counter_cache_columns(klass, reflection, counting)
            end
          end
          columns.map(&:to_s).uniq & klass.column_names
        end

        private

        # Identity-bearing columns owned by sibling concerns (see module docs).
        def auto_reset_columns(klass)
          columns = TIMESTAMP_COLUMNS.dup
          columns.concat(generator_columns(klass))
          columns << klass.auditable_into if concern?(klass, :Auditable)
          columns << klass.soft_delete_field if concern?(klass, :SoftDeletable)
          columns.concat(lockable_columns(klass)) if concern?(klass, :Lockable)
          columns
        end

        # Columns whose values are generated per record (slug, tokens, sequence
        # numbers) — each concern regenerates them on the copy's save.
        def generator_columns(klass)
          columns = []
          columns << klass.friendly_id_config.slug_column if concern?(klass, :Sluggable)
          columns.concat(token_columns(klass)) if concern?(klass, :Tokenizable)
          columns << klass.hashable_field if concern?(klass, :Hashable) && klass.hashable_field
          columns.concat(sequence_columns(klass)) if concern?(klass, :Sequenceable)
          columns
        end

        # A token and its `expires_in:` stamp must be cleared together. Blanking
        # only the token leaves the copy with a fresh secret carrying the
        # original's expiry — often already in the past, so the copy's token is
        # born dead.
        def token_columns(klass)
          klass.tokenizable_fields.flat_map do |field, config|
            next field unless config[:expires_in]

            [field, klass.tokenizable_expiry_column(field)]
          end
        end

        # The lock stamp AND the unlock token: a copy is born unlocked, so it must
        # not inherit a live unlock link. Leaving the token would also put the
        # same secret on two rows, and unlock_by_token's lookup would then pick
        # an arbitrary one.
        def lockable_columns(klass)
          [klass.lockable_locked_at_field, klass.lockable_unlock_token_field].compact
        end

        def sequence_columns(klass)
          klass.sequenceable_config.flat_map do |field, cfg|
            [field, cfg[:into], sequence_period_column(cfg)].compact
          end
        end

        # A custom period_column (a finalized_at stamp) belongs to the number it
        # anchors, so it is cleared with it; created_at is already a timestamp
        # reset.
        def sequence_period_column(cfg)
          column = cfg[:period_column]
          column unless cfg[:reset] == :never || TIMESTAMP_COLUMNS.include?(column.to_s)
        end

        # By NAME, never a bare constant: a concern still behind its autoload
        # was never loaded, so no class includes it — answered without loading
        # it (Sluggable's autoload would otherwise require friendly_id just to
        # say "no"). A concern that was never defined at all (duplicable.rb
        # required without the gem's loader) is equally not included.
        def concern?(klass, name)
          models = ConcernsOnRails::Models
          return false if models.autoload?(name) || !models.const_defined?(name, false)

          klass.include?(models.const_get(name, false))
        end

        def counter_cacheable_columns(klass, child)
          return [] unless defined?(ConcernsOnRails::Models::CounterCacheable) &&
                           child.include?(ConcernsOnRails::Models::CounterCacheable)

          child.counter_cacheable_rules.filter_map do |rule|
            target = counter_cache_safe_klass(child.reflect_on_association(rule[:association]))
            rule[:count_column] if target && klass <= target
          end
        end

        # A polymorphic belongs_to counts on whichever owner declared the
        # matching `has_many ..., as:`; a plain one on its own target class.
        def native_counter_cache_columns(klass, reflection, child)
          child.reflect_on_all_associations(:belongs_to).filter_map do |belongs_to|
            next unless belongs_to.options[:counter_cache]

            owner = if belongs_to.polymorphic?
                      reflection.options[:as].to_s == belongs_to.name.to_s
                    else
                      target = counter_cache_safe_klass(belongs_to)
                      target && klass <= target
                    end
            belongs_to.counter_cache_column if owner
          end
        end

        # A reflection whose class can't be resolved (a typo'd class_name, a
        # model not loadable in this process) contributes no counters rather
        # than breaking every duplicate.
        def counter_cache_safe_klass(reflection)
          reflection&.klass
        rescue NameError, ArgumentError, ActiveRecord::ActiveRecordError
          nil
        end
      end
    end
  end
end
