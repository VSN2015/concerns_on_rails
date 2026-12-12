require "active_support/concern"
require "concerns_on_rails/core"
require "concerns_on_rails/support/column_guard"
require "concerns_on_rails/support/generated_values"
require "concerns_on_rails/support/primary_key"

# Loaded here — with the concern, on first use — rather than at gem boot, so
# apps that never include Sortable never load acts_as_list.
begin
  require "acts_as_list"
rescue LoadError
  raise ConcernsOnRails::MissingDependency,
        "ConcernsOnRails::Models::Sortable requires the acts_as_list gem. " \
        'Add `gem "acts_as_list"` to your Gemfile to use it.'
end

module ConcernsOnRails
  module Models
    module Sortable
      extend ActiveSupport::Concern

      # instance methods
      # include Sortable in model to enable sorting
      # Example:
      #   class Task < ApplicationRecord
      #     include Sortable
      #     sortable_by :priority
      #   end
      included do
        # declare class attributes
        class_attribute :sortable_field, instance_accessor: false
        class_attribute :sortable_direction, instance_accessor: false
        class_attribute :sortable_default_scope, instance_accessor: false
        # The columns acts_as_list's `scope:` queries (resolved like acts_as_list
        # does), so Encryptable can refuse an encrypted one declared later.
        class_attribute :sortable_scope_columns, instance_accessor: false
        include ConcernsOnRails::Support::GeneratedValues::Revertible

        # set default values
        self.sortable_field ||= :position
        self.sortable_direction ||= :asc
        self.sortable_default_scope = true if sortable_default_scope.nil?
        self.sortable_scope_columns ||= [].freeze

        # Explicit ordering that works regardless of the default_scope setting.
        scope :sorted, -> { order(sortable_field => sortable_direction) }

        # Evaluated lazily so `sortable_by ..., default_scope: false` takes
        # effect. Column validation happens once in the macro, not here — the
        # old per-relation-construction ensure_columns! re-checked the schema
        # on every query. A sticky ordering default_scope breaks `.last`,
        # `distinct.pluck`, window queries etc.; opt out and chain `.sorted`.
        default_scope { sortable_default_scope ? order(sortable_field => sortable_direction) : all }
      end

      # class methods
      # Example: Task.sortable_by(priority: :asc)
      # A real module (not `class_methods do`) so the helpers aren't constrained
      # by Metrics/BlockLength (the Stateable precedent).
      LABEL = "ConcernsOnRails::Models::Sortable".freeze
      MISSING_MODES = %i[append raise].freeze

      # acts_as_list assigns a new record's position in a before_create of its
      # own (`avoid_collision`, acts_as_list 1.0+), after every sibling's
      # before_save has run, so Auditable's creation entry left the position
      # out. Reported like Tokenizable's token (Support::GeneratedValues).
      # Prepended because acts_as_list's InstanceMethods are included after
      # this concern and would shadow an override here; create path only —
      # acts_as_list also calls avoid_collision from its before_update when a
      # record moves to another list.
      module GeneratedPosition
        private

        def avoid_collision
          return super unless new_record?

          ConcernsOnRails::Support::GeneratedValues.watch(self, [self.class.sortable_field]) { super }
        end
      end

      module ClassMethods
        include ConcernsOnRails::Support::ColumnGuard

        # Define sortable field and direction.
        # Example:
        #   sortable_by :position
        #   sortable_by position: :asc
        #   sortable_by position: :desc
        #
        #   sortable_by :position, use_acts_as_list: false
        #   sortable_by :position, scope: :list_id        # independent ordering within each list
        #   sortable_by :position, add_new_at: :top       # new records go to the top of the list
        #   sortable_by :position, default_scope: false   # no sticky ordering; chain .sorted
        def sortable_by(field_config = nil, use_acts_as_list: true, scope: nil, add_new_at: nil,
                        default_scope: true, **field_options)
          field, direction = resolve_sortable_config(field_config, field_options)
          scope_columns = use_acts_as_list ? sortable_resolve_scope_columns(scope) : []
          sortable_guard_encryptable_scope!(scope_columns)

          # set class attributes
          self.sortable_default_scope = default_scope ? true : false
          self.sortable_field = field
          self.sortable_direction = direction

          ensure_columns!("ConcernsOnRails::Models::Sortable", sortable_field, types: :integer)

          return unless use_acts_as_list

          # Thread acts_as_list's own options through (scope: for per-group ordering,
          # add_new_at: for where freshly-inserted rows land).
          list_options = { column: sortable_field }
          list_options[:scope] = scope unless scope.nil?
          list_options[:add_new_at] = add_new_at unless add_new_at.nil?
          acts_as_list(list_options)
          self.sortable_scope_columns = scope_columns.freeze
          prepend GeneratedPosition unless ancestors.include?(GeneratedPosition)
        end

        # Apply an explicit id order as positions — the "save this drag-and-drop
        # order" operation acts_as_list lacks — in ONE UPDATE (`SET position =
        # CASE id WHEN … END`) inside the current relation, in a transaction.
        # Rows in the relation but not in `ids` are pushed after them in their
        # current order (`missing: :append`) or make the call raise
        # (`missing: :raise`); ids outside the relation, duplicates and an
        # unknown `missing:` raise before anything is written. The first id gets
        # the top position; on a :desc list it gets the highest value instead.
        # Returns the number of rows updated. Bypasses acts_as_list callbacks by
        # design (no per-row shifting). A composite primary key has no single
        # column to CASE on, so it runs one UPDATE per row, inside the same
        # transaction (ids are [shop_id, id] tuples).
        def reposition!(ids, missing: :append)
          unless MISSING_MODES.include?(missing)
            raise ArgumentError,
                  "#{LABEL}: missing: must be :append or :raise (got #{missing.inspect})"
          end

          ordered = sortable_reposition_order(sortable_cast_ids(ids), missing)
          return 0 if ordered.empty?

          positions = sortable_positions_for(ordered)
          return transaction { sortable_write_composite_positions(positions) } if sortable_composite_key?

          node = Arel::Nodes::Case.new(arel_table[primary_key])
          positions.each { |id, position| node.when(id).then(position) }
          transaction { unscoped.where(primary_key => ordered).update_all(sortable_field => node) }
        end

        private

        # The columns acts_as_list will query for `scope:`, resolved as it does:
        # a Symbol gets `_id` appended unless it already ends in it or names an
        # association (then its foreign key); an Array's entries are column
        # names, a Hash entry's keys are columns held at fixed values. A String
        # is raw interpolated SQL — opaque here, so not inspected.
        def sortable_resolve_scope_columns(scope)
          case scope
          when Symbol then Array(sortable_scope_foreign_key(scope)).map(&:to_sym)
          when Array then scope.flat_map { |entry| entry.is_a?(Hash) ? entry.keys.map(&:to_sym) : [entry.to_sym] }
          else []
          end
        end

        def sortable_scope_foreign_key(name)
          return name if name.to_s.end_with?("_id")

          reflect_on_association(name)&.foreign_key || ActiveSupport::Inflector.foreign_key(name)
        end

        # acts_as_list's scope query is `where(column => value)`; on an
        # `encryptable` column that serializes a fresh envelope (random IV)
        # matching no stored row, so every record is alone in its list (each new
        # one gets position 1) and move/reorder touches nothing. Encryptable
        # mirrors this for the reverse order.
        def sortable_guard_encryptable_scope!(scope_columns)
          return unless respond_to?(:encryptable_rules)

          overlap = scope_columns & encryptable_rules.keys
          return if overlap.empty?

          raise ArgumentError,
                "#{LABEL}: scope: #{overlap.map { |f| ":#{f}" }.join(', ')} is an `encryptable` column; " \
                "acts_as_list's scope query would compare ciphertext (a fresh random IV per query), match no " \
                "row and treat every record as alone in its list. Scope by a non-encrypted column instead."
        end

        def sortable_composite_key?
          primary_key.is_a?(Array)
        end

        # Params arrive as Strings; compare on the primary key's own type. A
        # composite key's ids are tuples (`record.id` of a [shop_id, id] model),
        # cast one column at a time.
        def sortable_cast_ids(ids)
          return sortable_cast_composite_ids(ids) if sortable_composite_key?

          type = type_for_attribute(primary_key)
          Array(ids).map { |id| type.cast(id.respond_to?(:id) ? id.id : id) }
        end

        def sortable_cast_composite_ids(ids)
          columns = primary_key
          Array(ids).map do |id|
            id = id.id if id.respond_to?(:id)
            unless id.is_a?(Array) && id.size == columns.size
              raise ArgumentError,
                    "#{LABEL}: this model has a composite primary key (#{columns.join(', ')}); " \
                    "each id must be a #{columns.size}-element Array (got #{id.inspect})"
            end

            columns.zip(id).map { |column, value| type_for_attribute(column).cast(value) }
          end
        end

        # A composite key has no single column to CASE on, so each row is
        # written by its own UPDATE addressed through Support::PrimaryKey (the
        # caller wraps them in one transaction). The count of rows updated.
        def sortable_write_composite_positions(positions)
          positions.sum do |id, position|
            unscoped.where(ConcernsOnRails::Support::PrimaryKey.condition(self, id)).update_all(sortable_field => position)
          end
        end

        def sortable_id_list(ids)
          ids.map { |id| id.is_a?(Array) ? id.inspect : id }.join(", ")
        end

        # The relation's members in the requested order, validated: no
        # duplicates, nothing foreign, and the unlisted rest appended (or raised).
        def sortable_reposition_order(ids, missing)
          duplicates = ids.tally.select { |_id, n| n > 1 }.keys
          raise ArgumentError, "#{LABEL}: duplicate id(s) #{sortable_id_list(duplicates)} in ids" if duplicates.any?

          key_columns = ConcernsOnRails::Support::PrimaryKey.columns(self)
          current = all.reorder(sortable_field => sortable_direction, **key_columns.to_h { |column| [column.to_sym, :asc] })
                       .pluck(*key_columns).uniq # a joined has_many repeats a row
          unknown = ids - current
          raise ArgumentError, "#{LABEL}: id(s) #{sortable_id_list(unknown)} are not in this relation" if unknown.any?

          rest = current - ids
          if rest.any? && missing == :raise
            raise ArgumentError,
                  "#{LABEL}: #{rest.size} record(s) in this relation are missing from ids (pass missing: :append to push them after)"
          end

          ids + rest
        end

        # [[id, position], ...] from the top of the list; reversed for :desc so
        # the first id sorts first.
        def sortable_positions_for(ordered)
          top = sortable_top_of_list
          positions = Array.new(ordered.size) { |index| top + index }
          positions.reverse! if sortable_direction == :desc
          ordered.zip(positions)
        end

        def sortable_top_of_list
          method_defined?(:acts_as_list_top) ? new.acts_as_list_top : 1
        end

        def resolve_sortable_config(field_config, field_options)
          if field_config.nil? && field_options.any?
            # `sortable_by position: :desc` — the trailing keywords ARE the config.
            field_config = field_options
          elsif field_options.any?
            # `sortable_by :position, ad_new_at: :top` — a typo'd option used to
            # ride into **field_options and vanish silently.
            raise ArgumentError,
                  "ConcernsOnRails::Models::Sortable: unknown option(s): #{field_options.keys.join(', ')}"
          end
          # A bare `sortable_by` keeps the documented defaults (:position asc)
          # instead of crashing on nil (pre-1.22 NoMethodError).
          field_config = sortable_field || :position if field_config.nil?

          field, direction = parse_sortable_config(field_config)
          unless %i[asc desc].include?(direction)
            # Raise instead of the old silent :asc fallback — a misspelled
            # direction reordered the whole default scope without a whisper.
            raise ArgumentError,
                  "ConcernsOnRails::Models::Sortable: direction must be :asc or :desc, got '#{direction}'"
          end
          [field, direction]
        end

        def parse_sortable_config(config)
          if config.is_a?(Hash)
            if config.size > 1
              raise ArgumentError,
                    "ConcernsOnRails::Models::Sortable: pass exactly one field => direction pair, " \
                    "got #{config.inspect}"
            end
            key, value = config.first
            [key.to_sym, value.to_s.to_sym]
          else
            [config.to_sym, :asc]
          end
        end
      end
    end
  end
end
