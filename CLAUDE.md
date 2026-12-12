# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Commands

```sh
# Run all tests (use the asdf-pinned Ruby; see Gemfile.lock PATH pin)
ASDF_RUBY_VERSION=3.2.2 bundle exec rspec

# Run a single spec file
ASDF_RUBY_VERSION=3.2.2 bundle exec rspec spec/concerns/models/publishable_spec.rb

# Run a single example by line number
ASDF_RUBY_VERSION=3.2.2 bundle exec rspec spec/concerns/models/publishable_spec.rb:28

# Run against one Rails line from the CI matrix (6.0, 6.1, 7.0, 7.1, 7.2, 8.0, 8.1)
ASDF_RUBY_VERSION=3.2.2 BUNDLE_GEMFILE=gemfiles/rails_6.0.gemfile bundle exec rspec

# Build the gem
gem build concerns_on_rails.gemspec

# Install locally (version comes from lib/concerns_on_rails/version.rb)
gem install ./concerns_on_rails-<VERSION>.gem
```

## Architecture

This is a Ruby gem providing a collection of `ActiveSupport::Concern` modules that Rails
**models** and **controllers** include directly. There is no Rails app — tests use an
in-memory SQLite database configured in `spec/support/database.rb`, with a
`TestModel < ActiveRecord::Base` (abstract) base for spec model classes, and a
dependency-free `FakeController` harness (`spec/support/controller_test_harness.rb`) for
the controller concerns.

Model concerns live in `lib/concerns_on_rails/models/<name>.rb`, controller concerns in
`lib/concerns_on_rails/controllers/<name>.rb`, and shared internal helpers in
`lib/concerns_on_rails/support/<name>.rb`. `lib/concerns_on_rails.rb` is the loader —
fully autoload-based since the post-1.22 DX wave (each concern file requires the support
helpers it uses, plus `concerns_on_rails/core` — `MissingDependency` and the gem-level
singletons `deprecator`/`config`/`setup`/`encryption`/`filter_parameter_registry` — when it
touches one, so direct requires still work; `spec/concerns/direct_require_spec.rb` requires
every model/controller file alone in a subprocess). `friendly_id`/`acts_as_list` load lazily
with Sluggable/Sortable (absent gem → `ConcernsOnRails::MissingDependency`, a LoadError
subclass). Top-level aliases for the pre-1.6 module paths (e.g. `ConcernsOnRails::Sluggable`)
resolve lazily via `const_missing` in `lib/concerns_on_rails/legacy_aliases.rb` (serialized by a reentrant Monitor, so a racing first reference never re-defines the constant). Gem-wide
config lives behind `ConcernsOnRails.setup` (`lib/concerns_on_rails/configuration.rb`);
its `cache_store` (store or Proc) is the fallback store for Throttleable/Idempotentable.

Most model concerns follow the same pattern: `class_attribute` defaults in `included do`,
a `class_methods` block with a `<concern>_by` configuration macro, and instance methods.
The macro validates that configured columns exist via `Support::ColumnGuard#ensure_columns!`
and raises `ArgumentError` if not. (Field-transform concerns — `normalizable`,
`monetizable`, `maskable`, `sanitizable` — use a bare-verb macro that takes `*fields, with:`
and may be called multiple times, rather than the `<concern>_by` form.)

### Model concerns (`lib/concerns_on_rails/models/`)

- **`Sluggable`** — wraps `friendly_id` (`:slugged`). Regenerates the slug when the source
  field changes to a value with a usable candidate (a cleared/blank source keeps the slug, never a
  bare uuid — except on a NOT NULL slug column, which keeps the uuid fallback rather than raising), backfills a blank slug (an ASSIGNED `""`/nil too, whenever the source is present), and
  won't overwrite an explicitly-assigned non-blank slug.
  Options: `history:`, `scope:` (a column, an association, or an Array of them), `reserved_words:`, `finders:`. A saved record whose `scope:`
  column changes keeps a slug the new scope has free and rebuilds one that scope already holds (live or, with `history: true`, another record's history). With `history: true` friendly_id's own history finder is not scope-aware: a mover's stale history row can still match the old slug in the new scope's relation.
- **`Sortable`** — wraps `acts_as_list`; `default_scope` orders by the configured
  field/direction. `sortable_by :position` / `position: :desc`; `scope:` (an `encryptable`
  column is refused, either order), `add_new_at:`, `use_acts_as_list: false`; `reposition!` also works on a composite primary key (`[shop_id, id]` tuples, one UPDATE per row); it renumbers only the rows its relation shows, so rows a default scope hides (SoftDeletable trash) keep their positions and can collide once restored.
- **`Publishable`** — timestamp (default `published_at`) **or** boolean column; scopes
  `.published/.unpublished/.scheduled/.draft` (affixable via `prefix:`/`suffix:`) branch on
  the column type. `default_scope: true` hides unpublished (ONE flag-driven default_scope,
  registered only once a class first asks; an omitted `default_scope:` keeps the inherited
  flag, an explicit `false` turns it off). Lifecycle hooks:
  `before/after_publish`, `before/after_unpublish` (`publish!` is a no-op on a stored (not new, destroyed included) record whose SAVED state is published and whose column has no unsaved change, saving any other pending changes; read through the private `publishable_published?`; `unpublish!` mirrors it for a draft — a blank saved column, `publishable_draft_value?` — while a scheduled row is still cleared). Batch `publish_all`/`unpublish_all`
  (atomic; single-UPDATE fast path when the hooks/bang methods are unoverridden AND the
  model has no validators — `update` in the per-record path runs them, `update_all` doesn't —
  and never on an STI table: those always use the per-record path).
  Every hooked verb (here and in SoftDeletable/Expirable/Activatable/Stateable/Anonymizable)
  runs through `Support::HookedWrite` (a veto restores a NEW record's identity too). The boolean `.published` predicate is an Arel
  Grouping (`= TRUE`) so `default_scope: true` never pre-sets new records (Rails 6.0 can't
  unscope a Grouping, so it alone uses `<> FALSE`); unpublishing a boolean writes `false`, never NULL.
- **`SoftDeletable`** — timestamp (default `deleted_at`) + `default_scope` hiding deleted
  rows (opt out with `default_scope: false`); scopes affixable via `prefix:`/`suffix:`.
  `soft_delete!`/`restore!` (no-ops only on the SAVED state: stored, stamp unchanged, saved stamp already in the target state; other pending changes are saved; an unsaved stamp assignment is written, with hooks and cascade), batch `soft_delete_all`/`restore_all` (atomic, routed through
  `Support::BatchOps`; per-record on an STI table), `really_destroy_all`/`really_delete!` for hard deletes (`really_delete!` leaves the instance
  `destroyed?`, as AR's `delete` does). `destroy_all`
  is CONTEXTUAL: on the class it soft-deletes (count); on a relation / non-`:through` association
  (records; prepended into the generated relation classes, `Support::ContextualDestroy`) a live
  record is soft-deleted, and an ALREADY soft-deleted one is destroyed for real ONLY when the
  relation came from THAT model's trash scope (`only_deleted`/`soft_deleted`/`deleted_within`/
  `with_deleted`, affixed or not, tagged with a per-base-class `TrashScope` module via `extending` that
  survives chain/merge/association scopes; merge also copies ANOTHER model's tag, so `trash_scope?`
  requires the tag's model to share the relation's base_class) — every other relation, any
  `default_scope: false` one included, leaves the trash alone; the trashed set is fixed at the START
  of the call (pluck/records), so a row the call itself trashes is never purged, and each purge
  re-checks (EXISTS, no row lock) the row is still trashed in the DB (`soft_delete_purge!`: true purged / false vetoed /
  nil skipped). A purged parent first purges its TRASHED cascade children of any stamp, a visited
  set of [base_class, id] stops cascade cycles, the purge pass ignores a cascaded association's own limit/offset, and a vetoed child rolls the parent back (relation:
  skipped; association: RecordNotDestroyed). After an association `destroy_all` the association cache is `reset`
  (not marked loaded-and-empty), so a `default_scope: false`/`with_deleted` association still shows its trash. The association form rides Rails' own `delete_or_destroy` (before/after_remove,
  marks the loaded instances, nil on abort; a rolled-back association/loaded-relation `destroy_all` restores every instance it was handed, `HookedWrite.restoring(records, klass)` wrapping the batch transaction); a loaded / limited / composite-key / disable_joins relation
  acts on its records as loaded (deduped by id), live vs trashed decided on the SAVED stamp (an unsaved stamp is still soft-deleted; a destroyed instance is skipped; a partial `select` omitting the stamp raises MissingAttributeError). Rails' OWN maintenance stays hard (HMT
  `delete_records(:destroy)` wrapped in a fiber-local ONE-SHOT hard context for the join model: owner
  `through:, dependent: :destroy`, link removal; a callback's own `destroy_all` is soft again);
  `relation_destroy_all: :hard` opts out; instance `destroy`, `dependent: :destroy`, `assoc.destroy(c)`,
  collection `replace` and nested `_destroy` are Rails' (hard; a soft-deleted parent doesn't trigger
  `dependent:` — use `cascade:`). Hooks:
  `before/after_soft_delete`, `before/after_restore`. The default scope's `deleted_at IS NULL`
  is its own Arel node (`DefaultScopePredicate`), so the batch verbs peel exactly it — never
  a caller's identical predicate (`without_deleted.really_destroy_all` keeps the trash). The
  default scope records no `unscope`, and the named scopes (and Publishable's negative ones) peel via
  `Support::AssociationScope.unscope_own` (by Arel attribute; by name on 6.0) — recorded, so
  `has_many -> { with_deleted }` still works, but a `merge` never strips another table's column.
- **`Hashable`** — one random identifier column. `type:` `:hex`/`:uuid`/`:integer`/`:custom`,
  `length:`, `alphabet:`, `unique:` (retry on collision).
- **`Tokenizable`** — multiple security-token columns. `type:` `:urlsafe`/`:hex`/
  `:alphanumeric`/`:numeric`, `length:`; `regenerate_/revoke_/<field>?` + uniqueness retry.
  `authenticate_by_`/`consume_` look up only a String or Integer (a Hash/Array/Parameters param, or a String with a NUL byte → nil); `consume_` works on a composite primary key (via `Support::PrimaryKey`).
- **`Sequenceable`** — ordered reference numbers (invoice/order numbers). `into:`, `prefix:`,
  `padding:`, `scope:`, `reset:` (`:year`/`:month`/`:day`), `template:`, `assign:`
  (`:create`/`:manual`), `period_column:` (default `created_at`; the datetime column the `reset:` MAX range, token and `sequenceable_period_time` read — `assign_<field>!`/the create path stamp it when blank; part of the format tuple, so a different one under an identical printed format is refused at macro time (declare it on the declaring class or an `assign:`-only re-declaration; ignored under `reset: :never`); refuses `updated_at`/non-date types (`created_at` unchecked); rows numbered before a switch, NULL there, still count by `created_at` and display by it (`period_time`/`base_time` take the field); a `date` column is stamped in the field's zone; a Duplicable copy blanks it), `time_zone:` (`reset:` periods — MAX range AND token — are cut in ONE
  fixed zone, default `Time.zone_default` resolved at use time, never the request's `Time.zone`;
  `sequenceable_period_time(field)` hands that instant to templates). Under STI the
  series is MAX over the DECLARING class's relation (an abstract declarer falls back to the
  receiver's concrete STI base): base-declared numbers table-wide, per-subclass declarations
  number per type, and a subclass that re-declares can leave a GAP in the parent series but
  never a duplicate (`scope: :type` for gap-free per-type series; index `(type, column)`).
  A re-declaration passing ONLY `assign:`/`time_zone:` inherits the rest — the Draft case;
  any other call (a bare one too) restates the format from the defaults. Its owner is the first
  inherited owner whose full format tuple is IDENTICAL (Procs by identity, so a Draft
  re-declares only `assign:`), else itself; sharing an owner under `reset:` needs both zones
  omitted or both explicit and equal (macro-time raise, skipped across numbering relations).
  One symbol `before_create` per field, at its first `:create` declaration, reads `assign:` at
  run time. With `into:` + `reset:` (no `template:`) the MAX also counts rows whose STORED
  value carries the period's `prefix+token+separator` stem (pre-fix request-zone numbers).
  `assign_<field>!` restores the field on a failed save so a UniqueRetry retry draws afresh.
- **`Schedulable`** — start/end window (`starts_at`/`ends_at`); `current`/`upcoming`/`expired`
  scopes (affixable via `prefix:`/`suffix:`) + predicates. The predicates (and Expirable's/Publishable's)
  cast the instant through a `date` column's type (`TimeValue.predicate_bound`; any other column's bound is left
  unchanged), so a `date` column agrees with its scopes.
- **`Expirable`** — single expiry column (default `expires_at`); `active`/`expired`/
  `expiring_within` scopes (affixable via `prefix:`/`suffix:`). Batch `expire_all` (single-
  UPDATE fast path when `expire!` is unoverridden AND the model has no validators; never on STI).
  `expire!`/`expire_all` with nil/blank mean "now"; an unparseable time raises before hooks;
  neither pushes a saved expiry later (`expire!` is then a no-op that still saves the record's other pending changes; only `expire_in!`/`extend_expiry!` may, and both raise ArgumentError for anything but a finite Duration/Numeric; `extend_expiry!` also for a non-positive `by:`). On a `date` column `expire!`'s hook decision, its blank-time default (today's Date) and `time_until_expiry` (0 when `expired?`, else to the start of the date in `Time.zone`) and `extend_expiry!`'s expired-or-live base all work in `Time.zone`, never ENV TZ.
  When affixed, Expirable/Activatable/Schedulable also define AFFIXED predicates (plain
  ones kept; internal logic uses private checks, so sibling collisions can't flip
  `toggle_active!`, and the batch verbs build their row predicates inline); an affixed predicate
  shadowing a different column's query method raises, and so does an affixed predicate/scope name another
  gem concern already generates (`Affix.refuse_sibling_names!`).
- **`Activatable`** — boolean active flag (default `active`); `active`/`inactive` scopes
  (affixable via `prefix:`/`suffix:`), `activate!`/`deactivate!` (no-ops, saving other pending changes, on a stored (not new) record whose SAVED flag is already in the target state; a new record or an unsaved flip transitions)/`toggle_active!`. Batch
  `activate_all`/`deactivate_all` (same validators-gated, never-on-STI fast path as Publishable/Expirable).
- **`Stateable`** — lightweight string-backed state machine: states, `default:`,
  `transitions:`, `prefix:`/`suffix:`, `lock:`, `timestamps:` (`<state>_at` stamped on entry;
  Rails-owned `created_at`/`updated_at` refused at macro time; NOT affixed; an event whose affixed name is
  `transition` is refused too — its `transition!` would hit the generic hooks). A generated
  method/scope overriding an AR or sibling-concern method raises at macro time (the reverse
  order via `Affix.refuse_stateable_names!`), EXCEPT a SoftDeletable/Publishable/Schedulable
  include-time default scope on the class's OWN singleton (concern included first), which
  that concern's later affixing macro renames — until it does, the shared scope raises when
  called. Re-declaring retires the previous declaration's stale names — only the exact
  UnboundMethods it recorded, never a user's own override (removed on the class; in a
  subclass hidden behind private stubs in a `RetiredMethods` module — never `undef_method`,
  which would block later includes; a dropped state hands an include-time scope back) — and
  captures the field's cast type per declaring class. Guarded `<event>!` + `may_<event>?`, `before/after_transition` plus
  per-event `before_/after_<event>` hooks (invoked with `send`, so private overrides work).
  Batch `transition_all(event)` — deliberately NO fast path, since the per-record path runs
  validations via `update!` and `update_all` would skip them; on an STI table each record is judged by
  its own class's declaration (the SQL filter admits any loaded subclass's `from:`); under `lock: true` it reads each guard
  under the row lock, so a row moved concurrently is skipped (a single `<event>!` still raises); a record failing
  validation raises `RecordNotSaved` (own record only, `e.record.equal?(record)`; batch rolled back), another record's
  `RecordInvalid` from a hook propagates, the single `<event>!` raises `RecordInvalid`.
- **`Searchable`** — LIKE search across columns via Arel `matches`. `mode:` `:any`/`:all` (`:all` ANDs at most `MAX_TERMS` (32) distinct words: repeats dropped, extras ignored),
  `match:` `:contains`/`:prefix`/`:exact`, `case_sensitive:` (Postgres only), `ranked:` (a grouped or
  DISTINCT relation is returned unranked — its rank CASE would sit outside the GROUP BY / SELECT list).
- **`Normalizable`** — `before_validation` normalization + a `before_save` backstop (run by the
  prepended `Support::TransformBackstop` dispatcher, below) for saves that skip validation (so an earlier sibling `before_save` — Addressable's
  fingerprint — sees the stored value; a field the validation pass already normalized is
  skipped, so a Proc runs once per save — a repeat validation (`save if valid?`) skips it
  too, and `reload` drops the record). Sanitizable `on: :write`, Taggable and Addressable
  have the same backstop, but re-record the values in `after_validation`, so a later
  `before_validation`'s rewrite is never re-processed (Normalizable's `settle:` step
  normalizes only a field NO transform handled or one rewritten by non-transform code — a slug
  built in a validate step — never a sibling transform's output: every transform records what it
  wrote, `Support::TransformBackstop.wrote`/`wrote?`; the per-save records survive a halted or
  rolled-back save and are dropped after a successful one, so a retry runs a Proc once).
  All four backstops run in ONE prepended dispatcher (`Support::TransformBackstop`, an inheritable
  list in `before_validation` order; Normalizable's re-check is a `settle:` step after all of
  them), never one prepend each, which ran them in reverse. Presets (`:email`, `:phone`,
  `:squish`, …) or a Proc. (On Rails 7.1+, native `normalizes` is an alternative.)
- **`Taggable`** — delimiter-joined tags in one string column (no join table). `tagged_with`,
  `all_tags`, boundary-safe and LIKE-escaped (tag and delimiter); tags are stripped of
  Unicode whitespace, and a tag cannot start or end with part of a self-overlapping delimiter (`"--"`; the part is dropped).
- **`Sanitizable`** — opt-in HTML sanitization (`on: :read` reader by default, or `:write`;
  a persisted record's unchanged fields are never re-written). Write-mode `:strip` stores PLAIN TEXT: entities decoded except `&lt;`/`&gt;` and any `&`
  that would read back as a character reference (idempotent, never markup, linear time).
  `as_json(sanitized: true)` (and Maskable's `masked: true`) carry the flag through EVERY
  nested `include:` level, also past a model without the concern.
- **`Maskable`** — non-destructive display masking (`masked_<field>` readers): `:email`,
  `:phone`, `:credit_card`, `:last4`, `:all`, or a Proc. `masked_attributes` (and Sanitizable's
  `sanitized_attributes`) leave out a column a partial `select` did not load.
- **`Monetizable`** — integer-cents money accessors via BigDecimal: `<name>`, `<name>=`,
  `formatted_<name>`; `unit:`, `precision:` (default: max(2, a power-of-ten subunit's decimals)),
  `delimiter:`, `separator:`, `subunit_to_unit:`.
  The writer reads its own formatted output back (unit at start/end only, grouped
  delimiters — never a leading `0` group, locale separator); garbage, non-finite and oversized input (an amount past the cents column's integer range included) → nil (a Rational
  converts). A separator equal to the delimiter, or empty with decimals, raises (macro and
  per-call override). An `encryptable` cents column is refused at macro time, either order.
- **`Addressable`** — postal-address normalization + format validation across columns;
  `full_address`, `address_complete?`, `verify_with:`. `fingerprint:` is stamped in a
  PREPENDED `validate` (after every before_validation, before app validations) + `before_save`.
  `normalize_country:` also maps `AddressData::COUNTRY_ALIASES` ("UK", long/official/former
  names; diacritics folded).
  `default_country:` is canonicalized to an alpha-2 at the macro (an unrecognized one raises;
  `nil` = none).
- **`Auditable`** — single-column JSON change history ("paper_trail-lite"). `auditable_by
  *fields, into:, actor:, max_entries:, max_value_length:`; `audit_trail` /
  `last_change_for` / `audited_changes_since` / `clear_audit_trail!`. Captured at the write
  boundary (`Support::WriteBoundary`, after Encryptable's blind index), never in a callback. Detects a native JSON column through `Support::NativeJson`, like Storable. A String value that is not valid UTF-8 (a binary digest, nested ones too) is stored as `"base64:<strict Base64>"` (a real String with that prefix is indistinguishable; `max_value_length` then keeps the first N BYTES, encoded, plus `…`), binary text that IS valid UTF-8 as that text. Storable and Auditable parse JSON with `allow_duplicate_key: true` (last key wins; json >= 3 raises otherwise) and, on a native column Rails read as nil, re-parse the raw String the same way (`NativeJson.reread`; not for `attribute_was`, and not when the attribute has unsaved changes).
- **`Lockable`** — failed-attempt tracking + account lockout ("Devise lockable-lite").
  `lockable_by attempts:, locked_at:, max_attempts:, unlock_in:, prefix:/suffix:`;
  `register_failed_attempt!` (atomic SQL increment, conditional on the ROW's `locked_at` being NULL/lapsed; losing it adopts the lock and its attempts via `lockable_adopt_current_lock!`), `access_locked?` (lazy expiry),
  `lock_access!` (one conditional UPDATE claimed only while the row is unlocked — a stale
  concurrent instance adopts the existing lock/token and fires no hooks; readonly/destroyed
  preconditions replicated; `register_failed_attempt!`'s quiet lapsed-lock clear is conditional
  the same way) / `unlock_access!` (row-decided like `lock_access!`: a locking read in its savepoint, hooks only when the row was locked; `update_all` with lock_version pinned) + before/after hooks,
  composite primary keys work (every row condition goes through `Support::PrimaryKey`); `register_failed_attempt!` on a readonly/destroyed unlocked record raises before incrementing; on an instance that READS locked, `register_failed_attempt!`/`lock_access!` check the row (one locking SELECT, adopting it; `lock_access!` false when the row is gone; `unlock_access!` too, with no hooks); `unlock_by_token` answers nil for a NUL-byte token; `reset_failed_attempts!` (one UPDATE conditional on the row's counter <> 0, lock_version pinned; raises on a readonly/destroyed record even at 0); expiry-aware `.locked`/`.unlocked` scopes. Batch
  `unlock_expired` (mirrors `unlock_access!`; per-record on an STI table, where each row is read under a lock and skipped unless ITS lock is still lapsed; no validators gate needed since
  `update_all` skips them; returns 0 without a query when `unlock_in` is nil).
  `unlock_token:` mints a self-service unlock link — timing-safe scoped finder, race-safe
  single-use consumption (one conditional UPDATE), TTL tied to `unlock_in`, claimed in its
  own savepoint so a vetoing hook puts the token back, Duplicable-reset and
  FilterParameterRegistry-registered. An `encryptable` unlock_token is refused (either order).
- **`Aliasable`** — full association aliasing: `alias_association :new, :old`
  (alias_method argument order, repeatable, declared after the source). Read/write/
  build_/create_/ids delegators + a renamed reflection copy so joins/includes/
  where-hash resolve; one loaded cache (`#association` override routes the alias to
  the source proxy), callbacks run once. HABTM rejected; `:through` supported
  (`source:` pinned on the copy); aliases inherited; re-declaring with the same
  source in a subclass refreshes; repointing at a different source raises. Options:
  `only:`/`except:` (method groups), `deprecated:` (warns via
  `ConcernsOnRails.deprecator`), `alias_foreign_key:` (belongs_to `_id`/`_type` pair).
- **`Storable`** — typed/defaulted/validated accessors over one JSON-or-text column
  ("store_attribute-lite"). `storable_by :settings, theme: {type:, default:, in:}`
  (repeatable, merges per column; `prefix:`/`suffix:` affix accessors); per key:
  reader/writer/`?` (boolean)/`_changed?`/`_was`/`reset_`. Manual JSON codec (never
  `serialize`; native-json and host-serialized columns auto-detected through `Support::NativeJson.column?`, shared with Auditable: Serialized / Type::Json / type `:json`|`:jsonb`), nil-vs-unset
  semantics, macro-time collision/type validation, ActiveModel::Type casting
  (`:decimal` stored as string, `:datetime` ISO8601 UTC microseconds; a `default:` on a key
  with an explicit `type:` reads back cast exactly as the same value stored would — `:json`
  excepted, an uncastable one nil; a key WITHOUT `type:` returns its default raw). `:decimal` writes (and Encryptable's `type: :decimal`, reads too: an out-of-bound stored value reads nil, its ciphertext untouched by `reencrypt!`, still counted by `needs_reencryption`, so keep its key id in `previous_keys`) go through `Support::NumericOperand.bounded_decimal` (<= 2,100 chars, exponent <= 1000, finite, no `_`; else nil; a BigDecimal of ~2,100+ digits is stored but its String echo through the writer reads nil). `where_<key>`
  raises on an `encryptable` column (ciphertext isn't JSON), in either declaration order.
- **`Encryptable`** — transparent per-field encryption for sensitive columns
  (AES-256-GCM, stdlib OpenSSL, no deps) via a custom `ActiveModel::Type` on the
  declared column, so reads/writes stay plaintext and siblings compose.
  `encryptable :ssn, :dob, type:, key:` (repeatable; column stores a versioned
  Base64 envelope — use `text`). Dirty tracking on plaintext (random IV never
  re-encrypts unchanged data; `changed_in_place?` decrypts the stored value so an in-place
  String edit is saved); `type:` reuses the
  Storable casters; keys from `ConcernsOnRails.configure_encryption` / per-field
  `key:` (PBKDF2, lazy Proc), missing key raises at first use (a DECLARED per-field key resolving to nil/"" — an explicit `key: nil` included — is a missing key for that field, never the global key; only an omitted `key:` uses it; `key:` must be a String or callable, else ArgumentError). `<field>_ciphertext`
  / `<field>_encrypted?` readers (read the DATABASE attribute behind any assignment —
  `encryptable_stored_value`, also Anonymizable's); wrong-key/tamper/malformed → `DecryptionError`.
  A `:datetime` field reports `type :datetime`, so ActiveRecord's own TimeZoneConverter wraps it
  exactly as `attribute :x, :datetime` (never re-declare per subclass: that drops `normalizes`);
  Rails 7.2+ decides that at declaration, so a late/subclass skip list raises when
  `_default_attributes` is built (skipped during `load_schema!` and `encryptable`).
  Normalizes-before-encrypt and masks-decrypted for free; a `serialize`/`normalizes` declared
  BEFORE `encryptable` on the field raises (its type would be replaced; 6.0's serialize composes);
  RAISES if a field is
  also `auditable_by` (either declaration order), or a friendly_id slug source — the
  `sluggable_by` field, a `candidates:` entry, an `alias_attribute` of one (chains followed),
  a bare friendly_id base (at the macro where it can, else at save), or a `searchable_by`/
  `taggable_by` column (either order; undeclared Taggable `:tags` at `tagged_with`) — Filterable on an encryptable field instead goes through the blind index for equality/`in` (`alias_attribute` followed) and fails every other operator closed —, or a
  `uniqueness:` attribute/`scope:` (either order — a later one via a `validates_with` override), or a
  Sequenceable / Sortable `scope:` (resolved as acts_as_list does; a String SQL scope isn't
  inspected) / friendly_id scope column (either order; a bare friendly_id after it, at save). Ciphertext is
  non-deterministic ⇒ unsearchable; opt into `blind_index: true` (or
  `{ column:, expression: }`) for a deterministic-HMAC companion column +
  `find_by_<field>`/`where_<field>`/`<field>_fingerprint` finders (nil values
  return none/nil, never `bidx IS NULL` matches). Key rotation: gem-level
  `key_id` / `previous_keys` config, envelope-driven multi-key decrypt, blind-index
  lookups match current + previous digests, `needs_reencryption` (case-exact SUBSTR on the
  4-char header prefix, binary cast on MySQL) / `reencrypt_all!` / `reencrypt!` /
  `<field>_key_id`; per-field `key:` fields sit outside rotation. Called on the class,
  `needs_reencryption`/`reencrypt_all!` cover the whole table (default_scope-hidden rows
  included); on a relation, exactly that relation. `reencrypt_all!`
  is the ONE `*_all` verb that deliberately skips `Support::BatchOps` — re-runnable,
  not atomic — and it never writes a field it could not decrypt. Each row is one
  `update_all` GUARDED on the ciphertext read at load (a concurrent write is
  skipped, never reverted), fields with unsaved changes are skipped, and a
  successful `reencrypt!` re-reads only the rotated columns (fields + blind indexes), never `reload`s, so
  pending edits survive; a blank `""` row is not counted by `needs_reencryption` and its `<field>_key_id` is nil. Fields auto-register with Rails
  filter_parameters via `FilterParameterRegistry` + the railtie. Blind indexes refresh at the
  write boundary (`Support::WriteBoundary`, after EVERY `before_*` callback) — on create EVERY
  indexed field (a copy never keeps its original's digest), on update changed fields; the finders run the
  lookup value through the field's Rails 7.1+ `normalizes` first. Decrypted text is UTF-8
  (binary only when invalid), and a stored `""` (a column default) reads as `""`; any other
  non-NULL column default is refused at macro time (it can never decrypt).
- **`CounterCacheable`** — conditional denormalized counters ("counter_culture-lite"),
  declared on the CHILD. `counter_cacheable_by association, count:, if:, touch:`
  (repeatable; belongs_to must be declared first; polymorphic and composite-key (foreign key, association primary key, `query_constraints:`) associations rejected;
  re-declaring the same association + `count:` REPLACES that rule, so an STI subclass can
  narrow it with `if:`; on an STI table the recount tallies each stored `type` under its
  class's rule — resolved via `find_sti_class`, never by instantiating, and an unresolvable
  type falls back to the base class's rule; a save that CHANGES the type judges the old
  state under the old type's rule and the new state under the new one's). Atomic `update_counters` adjustments inside
  the save transaction covering the reparent × condition-flip matrix;
  `recount_counter_caches!` drift repair (transactional, one UPDATE per
  distinct tally value). Destroy decrements only when the DELETE removed a row, reads the
  persisted FK/`if:` values, honours `belongs_to primary_key:`, and (like Rails) skips the
  decrement when a `has_many … dependent: :destroy` is removing the child (a `has_one`'s still
  decrements — maybe a replacement — with lock_version pinned). With `lock_version`
  on the parent, the loaded parent gets the delta + bump mirrored in memory; a rollback takes it
  back via `MirrorUndo`, its OWN transaction record (WeakRef to the parent, one per
  (transaction, parent), follows a savepoint released into a `joinable: false` parent; a column
  moves back while clean OR equal to the mirrors' ledger value; it also shifts the parent's pending start-transaction snapshot back by what that snapshot absorbed; Marshal-safe `OpenList` holder).
- **`Anonymizable`** — declarative right-to-erasure ("GDPR-lite").
  Not idempotent by design: `anonymize!` always re-applies every rule (a `:hash` pseudonym is re-hashed, hooks fire again); guard repeated jobs yourself (skip `anonymized?` records).
  `anonymizable *fields, with:` (presets :nullify/:redact/:hash/:email/
  :random_hex or callable; repeatable, rules merge; `stamp:` default
  :anonymized_at with `false` opt-out; `clear_audit_trail:`; `prefix:`/
  `suffix:` scope affixes). `anonymize!` = hooks + ONE update_columns UPDATE (an
  `update_all` bumping lock_version in SQL under optimistic locking)
  in a transaction (deliberately skips validations/callbacks; values
  serialize through attribute types so encryptable fields stay ciphertext) +
  reload. `anonymized?`, `.anonymized`/`.not_anonymized`, batch
  `anonymize_all!` (count of rows actually erased; skips stamped; a vetoed record is
  skipped, each record in its own savepoint; on the model it also reaches rows the gem's
  default scopes hide — `AssociationScope.without` peels only those — on a relation exactly
  that relation, like `reencrypt_all!`). Clears the Auditable trail when an
  erased field (a rewritten slug included) is tracked, and Addressable's `fingerprint:` when a
  mapped column is erased. Never blocked by crypto state: presence-only strategies never
  decrypt, and `:hash`/callables on an undecryptable value write a fresh random 64-hex.
  `slug:` (`:auto` default / `true` / `false`) rewrites a friendly_id slug built from an
  anonymized COLUMN to a random slug sized to the column limit (≥ 16 hex, collision retried)
  and deletes its history rows; `:auto` resolves `alias_attribute` sources but can't see through
  methods/Procs.
- **`Duplicable`** — concern-aware deep copy. `duplicable_by associations:,
  reset:, suffix:` (optional macro; associations validated at macro time —
  has_many/has_one deep-copied, HABTM re-linked, belongs_to/:through
  rejected). `duplicate`/`duplicate!(overrides)` blank identity columns
  automatically (timestamps, Sluggable slug, Tokenizable/Hashable tokens,
  Sequenceable numbers, Auditable trail, SoftDeletable stamp, Lockable
  attempts/locked_at, counter columns kept by children's CounterCacheable rules or native
  `counter_cache:`, and the TOP-LEVEL copy's acts_as_list position; a deep-copied child keeps its
  position only when its acts_as_list scope names the copied association's foreign key — the
  copy goes into the new parent's own list — else it is blanked too, an opaque String scope
  included; children are fed to acts_as_list in position order; a child/has_one target `marked_for_destruction?` — nested `_destroy` —
  is skipped, loaded or not, via `duplicable_without_marked`; edited/new target records win over their rows, loaded or not, via `duplicable_merge_loaded` (except one trashed only in memory: the SAVED stamp decides, so its stored row is copied); a HABTM copy re-links only PERSISTED records, to fresh rows read in one query by saved primary key, never the original's in-memory ones — known limit: validating the copy still writes a linked row a `before_validation` rewrites) so sibling concerns regenerate on save; a Duplicable
  child copies via its OWN rules (recursive graphs); `on_duplicate(copy)`
  hook. `duplicate!` re-reads the counters + `lock_version` of the copy and of every nested Duplicable copy inside its save transaction, with one SELECT per class in the copied graph (never per record).

### Controller concerns (`lib/concerns_on_rails/controllers/`)

- **`Paginatable`** — offset pagination (`paginated`, `pagination_meta`) + `X-*` headers. `paginate_by` re-declared in a subclass changes only what it passes (UNSET sentinel; `style:` re-derives both param paths); `page`/`per_page` are exact whole numbers (`ScalarParam.to_i` via `NumericOperand`, anything else the default); a grouped relation with a select list is counted as a subquery (a GROUP BY may name a select alias). A relation already carrying `limit`/`offset` is paged INSIDE that window (offset/limit combined on the caller's own relation; the COUNT bounded to `Support::CallerWindow.rows_in` = max(0, min(L, N - O))).
- **`Filterable`** — declarative URL-param filtering (`filter_by`: direct-where / `scope:` /
  `with:` lambda) + comparison operators (`?price_gte=` suffix or `?price[gte]=` bracket form,
  from a frozen allow-list mapped to fixed Arel nodes) and type coercion; an uncastable
  comparison value returns `none` (fail-closed), as does any operand with a NUL byte
  (`ScalarParam.nul_free?`; binary columns exempt), an enum column compares by label (an
  integer-backed one reads any non-label as a NUMBER via `NumericOperand`, so `gte 2` is `>= 2`;
  an unknown non-numeric label → `none`; never `EnumType#cast` on the raw operand), an unknown
  enum label drops out of equality/`in` (never `IS NULL`), `type: :datetime` reads a zone-less
  operand as the target column does (`Support::TimeValue.cast`: Time.zone on a zone-aware column,
  else default_timezone; a `with:` lambda uses Time.zone while `time_zone_aware_attributes` is on;
  never ENV["TZ"]), `:date`/`:time` are ActiveRecord's types, an `alias_attribute` field is resolved (`filterable_resolved_field`) before every enum / type / array / Arel lookup so it behaves exactly as its column, blank values are skipped in both forms, and
  `contains`/`starts_with` are case-insensitive (except under MySQL `_bin`/`_cs` collations)
  and fail closed on non-text and array columns. Numeric operands go through
  `Support::NumericOperand`: exact, never truncated (`gte 5.5` on an integer column is
  `>= 6`, `eq 5.5` is none), out-of-range answered per operator, oversized strings refused
  before any BigDecimal is built.
- **`Sortable`** — allow-listed, multi-column ordering from `params[:sort]` (uses `reorder`; an `alias_attribute` key resolves to its column on 6.0 too);
  the macro's `direction:` is case-insensitive and anything but asc/desc raises at class load.
- **`Respondable`** — standard JSON success/error envelopes (`render_success`/`render_error`),
  plus `render_created(data:, location:)` and `render_invalid(record)`; `location:`/`headers:`
  on `render_success` (names and values stripped of illegal bytes, `Link` appended
  case-insensitively, `Vary` appended through `Support::VaryHeader`, a caller's `*` replacing
  it). `respondable_by error_format: :problem_details` switches every error-rendering concern
  to RFC 9457 app-wide. The envelope and `ErrorEnvelope`'s inline branch render `ErrorEnvelope.renderable_status`
  (`:unprocessable_entity`/`:payload_too_large`/... renamed only when the running Rack dropped the old name, so
  Rack >= 3.1 without Rails 8.1 logs no deprecation; `rendered[:status]` is a symbol, Rack-version dependent); an
  app's OWN `render_error` override still gets the raw old symbol.
- **`ErrorHandleable`** — `rescue_from` for RecordNotFound / ParameterMissing / RecordInvalid; a private
  `process_action` hands the BadRequest Instrumentation raises for a malformed query string
  (before `rescue_from` is in scope) to the handlers, unless `:bad_request` was trimmed.
  `handled_error.concerns_on_rails` / `on_handled_error` report the exception the handler was
  invoked with (the `#cause` when Rescuable matched through a wrapper), nil for a direct call. RecordNotDestroyed and RecordNotSaved
  render generic messages ("Resource could not be deleted"/"Resource could not be saved"; no model name / id), `errors.full_messages` as `details`.
- **`Includable`** — allow-listed association sideloading (nested include trees via `Support::IncludeTree`,
  `requested_includes(as: :query | :paths | :json)`, `default:`, `strategy:`) + sparse fieldsets. A re-declaration replaces the association list but inherits omitted `fields:`/`default:`/`strategy:` (`default: nil`/`fields: {}` clear; an inherited default the new list lacks is dropped with a stderr warning).
- **`SecureHeadable`** — security response headers + native CSP DSL passthrough
  (`content_security_policy_for report_only:` is `true`/`false`/`:inherit` — omitted keeps the
  inherited or app-wide report-only flag, an explicit `false` enforces over it). The `:hsts` preset is skipped
  while `Rails.application.config.force_ssl` is on (read per request; detected by value, `PRESETS[:hsts].last`),
  so Rails' own `ssl_options[:hsts]` applies; header names compare case-insensitively (`merge_headers` keeps the
  first-registered spelling; each header is written under the spelling the response already carries).
- **`Localizable`** — per-request `I18n.locale` from params / `Accept-Language` (strict
  RFC 9110 q-values, stable order on ties; RFC 4647 Lookup truncation one subtag at a time,
  `zh-Hant-TW` → `zh-Hant` → `zh`; `-` and `_` match each other, case-insensitively,
  returning the app's own symbol). Like Timezoneable's zone, the locale stays
  active for `rescue_from` handlers and is always restored afterwards.
- **`Authorizable`** — declarative per-action authorization (`authorize_by`, `require_role`); the
  denial's envelope `code` follows its `status:` (401 `unauthorized`, 404 `not_found` — the same
  body as ErrorHandleable's 404 — else `forbidden`) and so does the default `message:` (404 `ErrorEnvelope::NOT_FOUND_MESSAGE`,
  401 "Unauthorized", else "Forbidden"; resolved at declaration via `Authorizable.denial_message`, an explicit one wins);
  `require_role` flattens its roles and raises at class load on an empty, nil or blank one.
- **`Throttleable`** — fixed-window rate limiting with an injectable atomic store. A rule
  without `name:` defaults to `"<DeclaringController>#rule<n>"`, so unrelated controllers
  never share a counter (subclasses share their parent's rule). The first-hit seed is
  written `raw: true` (only to a `write` taking options/`**`/`raw:` — a custom store naming just
  its keywords would raise), the only form MemCacheStore on Rails 6.0–7.0 can `increment`.
  `throttled_response` raises when nothing can render the 429 (no response object and no `render_error`), never failing open. Rate limiting itself fails OPEN on a cache-store outage (Rails stores swallow the error; documented — wrap the store to fail closed).
- **`Timezoneable`** — per-request `Time.zone` from params / header / cookie. The
  `available:` allow-list matches by canonical tzinfo identifier (exact name first, the
  allow-listed zone returned); a value that is not valid UTF-8 is no match. The action always
  runs inside `Time.use_zone` (also for the already-current zone), so an in-action
  `Time.zone =` never leaks to the thread's next request. It appends `Vary: Time-Zone` whenever the header
  source is on and `Vary: Cookie` whenever the cookie source is on (through `Support::VaryHeader`; `vary: false`
  opts out; independent of `response_header:`, which only controls `X-Time-Zone`).
- **`Idempotentable`** — `Idempotency-Key` response replay.
  Lives in the STANDALONE `idempotentable` gem (runtime dependency `>= 0.1, < 1`, published on
  rubygems.org; developed in the sibling repo `../idempotentable`,
  github.com/VSN2015/idempotentable). `ConcernsOnRails::Controllers::Idempotentable` is an alias for
  `::Idempotentable`; the bridge file points `Idempotentable.store` at
  `ConcernsOnRails.config.resolved_cache_store` unless the app set one first, so
  `ConcernsOnRails.setup { |c| c.cache_store }` still is the fallback (an app that writes `include ::Idempotentable`
  without ever referencing the alias does not load the bridge and sets `Idempotentable.store` itself). Errors render
  through `render_error` when present (private allowed), else an inline envelope; error messages start `Idempotentable:`.
  This repo's `spec/concerns/controllers/idempotentable_bridge_spec.rb` is the compatibility suite; the behavioural specs
  live in the gem. Declare halting filters before it (see the gem README, callback ordering); the default scope carries
  no principal (see the gem README, `idempotency_scope`).
- **`WebhookVerifiable`** — HMAC verification for inbound webhooks (`verify_webhook`):
  scheme presets `:stripe`/`:github`/`:shopify`/`:hex`/`:base64`, constant-time compare,
  Stripe timestamp tolerance, secret rotation; 401/400 before the action runs. `replay:` /
  `replay_ttl:` add replay protection for timestamp-less schemes (store must answer BOTH
  `#write` and `#read`; short claim promoted in an after_action (a lost claim with a nil read-back is re-claimed once, like Idempotentable, so a lapsed-but-undeleted FileStore entry still records the delivery), and released by a private
  around_action whenever the delivery wasn't processed — later filter halt, exception, any status outside 2xx/3xx; the claim value is a per-request token and release deletes only a claim still holding it;
  Stripe keys off the signed payload, not the parsed header). Rule lookup is by
  specificity: a rule naming the action beats any catch-all (most-derived class first),
  else the most-derived catch-all.
- **`CursorPaginatable`** — cursor/keyset pagination (no COUNT; `cursor_paginate_by
  order:, per_page:, max_per_page:` — `per_page:` must be positive, else ArgumentError at the macro; `cursor_paginated`/`cursor_pagination_meta`;
  `X-Per-Page`/`X-Count`/`X-Has-More`/`X-Next-Cursor` headers). Opaque table+order-pinned
  Base64 cursors, PK tiebreaker appended, Arel OR-expansion WHERE, `reorder`; bad cursors
  raise `InvalidCursor` → auto `rescue_from` renders 400. Opt-in: `bidirectional:`
  (prev cursors + `X-Prev-Cursor`/`X-Has-Prev`), `order_presets:`/`default_preset:`/
  `order_param:` (allow-listed client ordering; `InvalidOrderPreset` → 400),
  `predicate: :auto` (row-value tuple WHERE on PG/MySQL/SQLite, else OR-expansion); `predicate: :row` + a mixed-direction order/preset raises at the macro (and before page 1 for a per-call `order:`).
  A nullable ordering column forces the OR-expansion and sorts NULLs LAST in both
  directions (PG `NULLS LAST`, else a `CASE` key); boundaries are the stored values of
  columns selected UNALIASED (unselected → MissingAttributeError, nil-cast → ArgumentError);
  a `time` column's is its stored time of day in default_timezone, read back via `deserialize`
  (6.0/6.1 misread the ISO form's fraction, looping on the boundary row).
  A non-finite float boundary is minted as `"Infinity"`/`"-Infinity"`/`"NaN"` and accepted
  back only where the adapter stores it (SQLite binds a `9e999` literal); a date/time
  boundary that doesn't decode to a date/time is an InvalidCursor, and so is a non-binary
  String boundary that is invalid UTF-8 or (except on MySQL/Trilogy) carries a NUL byte, and a plain
  numeric boundary `Support::NumericOperand` does not read as :exact (precision, size). A binary
  boundary (binary PK tiebreaker / ordering column) travels as strict Base64 (not Base64 → InvalidCursor).
  Raises ArgumentError for a relation carrying limit/offset (`Support::CallerWindow.window?`).
- **`Deprecatable`** — standards-based endpoint deprecation. `deprecate_actions *actions,
  deprecated_at:, sunset_at:, link:, successor:, after_sunset:, header_format:, notify:`
  (repeatable; no actions = catch-all; LAST matching rule wins). Emits RFC 9745
  `Deprecation` (`@<unix>`, or `:legacy` `true`), RFC 8594 `Sunset` (httpdate),
  RFC 8288 `Link` rels (appended, never clobbered); `after_sunset: :gone` → 410
  (`endpoint_sunset`, raises when nothing can render it, inclusive boundary, headers still emitted, Respondable-aware);
  instruments `deprecated_endpoint.concerns_on_rails` via `on_deprecated_access`
  override point; `deprecation_active?`/`sunset_passed?` predicates.
- **`Cacheable`** — HTTP conditional GET + Cache-Control policies.
  `http_cache_actions *actions, visibility:, max_age:, must_revalidate:,
  no_store:, stale_while_revalidate:, vary:` (repeatable; no actions =
  catch-all; LAST match wins). `stale_resource?`/`set_cache_validators` (weak
  ETag, Last-Modified, RFC 7232 precedence; safe methods only — unsafe requests
  get neither 304 nor validators). `no_store` is also applied via
  `prepend_before_action :apply_http_no_store` (kept under its 1.36.2 name so `skip_before_action` of it still loads; a full opt-out also skips `apply_http_cache_headers`) plus a prepended around whose ensure re-applies it before rescue_from renders, only when the before ran, so rescue_from-rendered errors keep it, and empties Rails' `response.cache_control` hash (which would drop it at commit); positive
  freshness is emitted only for GET/HEAD with status 200/203/204/206/304 (never on
  rescued errors); `vary:` merges through `Support::VaryHeader`. Per-call `extras:`
  (any, nil included) force `private`, like a Vary-less `etag_with` source.
- **`Permittable`** — typed, validated params contracts + schema-drift guard.
  Lives in the STANDALONE `permittable` gem (runtime dependency `>= 0.8, < 1`, published on
  rubygems.org; developed in the sibling repo `../permittable`,
  github.com/VSN2015/permittable; 0.9+ needs Rails >= 6.1, so the Rails 6.0 line
  resolves 0.8). `ConcernsOnRails::Controllers::Permittable` is an alias for `::Permittable`
  (bridge file also pools `sensitive:` registrations into the shared
  filter_parameters registry); this repo's permittable_spec doubles as the
  compatibility suite. `permit_params *actions, root:, model:, unknown:,
  enforce:, mode:, desc:` + `required`/`optional`/`array`/nested DSL (`:json` free-form
  hashes, `nullable:`, `message:`, `format:` presets, `Permittable.fields` + `use` groups),
  strict coercion, `transform:`/`finalize`/`violate!` output reshaping, `permitted_params`
  / `permittable_violations` helpers; instruments `invalid_parameters.permittable`.
  Errors render through `Respondable#render_error` when included (so Respondable's
  `:problem_details` applies); the gem's own `Permittable.error_format = :problem`
  bypasses that delegation. Beyond the request: `mode: :monitor` rollout,
  `permittable:generate`/`:audit`/`:openapi` rake tasks, RSpec matchers
  (`permittable/rspec`), standalone `Permittable::Contract`, `check_column_types`.

### Support modules (`lib/concerns_on_rails/support/`)

`ColumnGuard` (schema validation; skips — returns false — when the schema is unreachable
so models stay loadable during `db:create`/`assets:precompile`; one call reports EVERY
missing column in a single error, whose `bin/rails generate migration` hint — typed via the
macro's `types:` argument — adds them all: `Add<Field>To<Table>` for one column,
`Add<Concern>ColumnsTo<Table>` for several), `ScalarParam` (untrusted
query-param coercion shared by the paginators/Filterable, incl. the one `per_page`
resolver with its absolute ceiling), `NumericOperand` (Filterable's exact numeric operand
reader; `bounded_decimal` is the Storable/Encryptable writers' decimal cast), `UniqueRetry` (bounded `RecordNotUnique` retry; `savepoint:` makes each attempt
its own savepoint so a retry works inside a caller's transaction on PostgreSQL),
`HookedWrite` (the one before-hook → write → after-hook path, plus `restoring(records, klass)` for batch rollbacks: own `requires_new`
savepoint, true only once the after-hook returns, and on abort the WHOLE AttributeSet (a
deep_dup, already-read mutable values deep-copied), the last save's mutations, forced changes
and the record's identity (a NEW record's too: `new_record?`/`destroyed?`/`previously_new_record?`/id) are put back — unread attributes restored raw, never
deserialized, so encrypted fields are never decrypted), `TransformBackstop` (stash merged per field across saves in one transaction; the ONE prepended
`before_save` dispatcher for the validation-skipping backstops of Normalizable, Sanitizable `on: :write`,
Taggable and Addressable, registered once per class hierarchy by `install`; runs them in
`before_validation` order, then each `settle:` method — Normalizable's re-check, Sanitizable's — after
all of them (the four per-save record Hashes plus `wrote` move into a stash in `after_save`: `committed!` discards it, `rolledback!` restores it; `dup`/`clone` copy them); its chain position is fixed at the FIRST transform concern's include), `NativeJson` (the one "native JSON attribute?" answer for Storable + Auditable: Serialized / Type::Json / type :json|:jsonb), `Locking` (keeping an instance in step with its
row around raw SQL: `mirror_bump!` copies Rails' `increment!` in-memory lock_version sync (+1, never
adopting the row's value; `by: -1` undoes it), `pinned` keeps an `update_all` from bumping lock_version,
`with_row_lock` reads named columns with SELECT … FOR UPDATE without reloading, and `with_locked_column`
— Stateable `lock: true`, Activatable `toggle_active!` — reloads a clean record under the lock
(`with_lock`) and reads + adopts only the column for one with unsaved changes), `PrimaryKey`
(the one-row `where` Hash for hand-built SQL, Rails 7.1+ composite keys included — never
`where(primary_key => id)`), `ErrorEnvelope` (the shared `render_error`-or-inline error
renderer used by the controller concerns except Idempotentable, which has its own private render path), `FilterParameterRegistry` (live
filter_parameters registry consulted by the proc `ConcernsOnRails::Railtie` appends at
boot), `EdgeSpace` (linear-time Unicode+NUL edge strip shared by Normalizable/Searchable/Taggable/Money; `nul: false` for Money), `CallerWindow` (a relation's own LIMIT/OFFSET window: `window?`, `rows_in` = max(0, min(L, N−O)), `page_window`), `Encryptor` (AES-256-GCM codec with a bounded PBKDF2 key cache), `RandomValue`,
`Callable` (arity-aware `invoke` for the callable options the macros accept — Throttleable
`by:`, WebhookVerifiable `secret:`, Deprecatable `notify:`, CounterCacheable `if:`,
Auditable `actor:`; deliberately NOT Throttleable `if:`'s dispatch),
`SlugSources` (what a friendly_id slug is built from — Sluggable's field/`candidates:` or a bare
friendly_id base, `alias_attribute` resolved — for the Encryptable/Sluggable guards and
Anonymizable's `slug: :auto`), `GeneratedValues` (producers that assign in `before_create` —
Tokenizable, Hashable, Sequenceable — report the columns they changed from their create path ONLY
(Hashable from its own callback after `assign_hashable_value`, never from the public method) to
Sluggable's slug hook; Encryptable's blind index and Auditable's entry derive later, at the write
boundary; each producer's before values are recorded on the record and `Revertible` (included by
every producer, overrides `rolledback!(*, **, &)` → super) puts them back when a create rolls back,
while the record is new again and the column still holds the generated value, so a retried `save!`
of the same record draws afresh; it also overrides `_create_record` and restores at the halt itself when the create callbacks halt (`throw :abort`), because inside a caller's transaction Rails swallows the Rollback and `rolledback!` never runs), `WriteBoundary` (overrides the private `attributes_for_create`/`_for_update`, which
Persistence calls after every `before_*` callback on 6.0–8.1; runs consumers in a FIXED order —
blind index, then audit — and adds only the columns they changed to the written list),
`EncryptedLookup` (equality on a maybe-
`encryptable` column: the blind index, or nil when there is none — Tokenizable's finders raise on
nil, the uniqueness prechecks skip), `TimeValue` (verb time arguments via `cast_argument!` — a
String must read as Time.zone.parse will: 4-digit year, no yday, date words or a resolved zone —
plus virtual-datetime cast/read, a non-mutating `utc`, and the portable 0001..9999 range for
Filterable/CursorPaginatable), `SequenceCalculator`, `HtmlSanitizers`, `Masker`, `Money`, `AddressData`, `IncludeTree` (nested include
allow-list trees + the includes/paths/as_json shapes for Includable), `ContextualDestroy` (SoftDeletable's relation/association `destroy_all`: the per-model `TrashScope`
marker, the start-of-call trashed set, `destroy_relation`, the association `SoftDestroy` path and the
one-shot hard context `ThroughMaintenance` sets around Rails' `HasManyThroughAssociation#delete_records`;
prepends installed lazily by the first SoftDeletable include), `Affix` (affixed
scope/accessor-name computation + `prefix: true` normalization, shared by Activatable,
Expirable, Lockable, Anonymizable, Stateable, Storable, Publishable, SoftDeletable and
Schedulable; the latter three additionally use its guarded scope capture/retirement — a
captured default-named scope is only retired when it's still recorded, still owned by the
class's own singleton, and still the exact method captured, so an overridden scope survives
and a subclass never rips a scope out from under its parent), `BatchOps` (the hook-ownership
fast-path predicate — every named instance method still owned by the concern, i.e.
unoverridden; `fast_path?` also refuses on sibling bookkeeping its `writes:` would skip: a
conditional CounterCacheable rule, Auditable tracking a written column — plus the transactional `find_each` batch runner shared by every `*_all` verb:
Integer count, DB-side filtering for idempotency, its own `requires_new` savepoint, rollback
via `ActiveRecord::RecordNotSaved` on a failed record (inside a caller's transaction too); the fast-path
checks (`unoverridden?`/`fast_path?`) also refuse on an STI table — `sti_table?`: a present
`inheritance_column` that is a real column — so a batch verb never takes the single UPDATE there, whether or
not a subclass exists or is loaded (it could override a hook, declare validations or re-declare the macro;
the per-record path is always correct, only slower) — `full_rows` (a partial `select` gets the MODEL's own star added — `*`, `table.*`, schema-qualified, an Arel star on the model's table; a joined table's star doesn't count — computed aliases kept; used by `run` and ContextualDestroy's unloaded relation, NOT by `each_record`, since CounterCacheable's recount and Anonymizable/Encryptable rely on partial-select semantics), and `each_record`, the ONLY way to `find_each` a relation: it strips the
ORDER (error_on_ignored_order), resolves a LIMIT/OFFSET to plucked PKs first (bare `find_each`
keeps the limit but pages by PK), and `limited_keys`' DISTINCT key subquery keeps the own-table star first and every computed select, dropping only plain own-table columns — accepted limit: a joined-table column, a 7.1+ Hash select or a comma-joined String repeating a column can still repeat `id` on PG/MySQL; a direct `each_record` caller selecting without the PK gets nil ids), yields each record once even over a has_many join (a
joined limited slice is re-plucked, then loaded unjoined — one instance per record)),
`AssociationScope` (`unfiltered(record, name)`, for the cascade and deep copies: the
association's own scope minus ONLY the gem's hiding predicates on the child's OWN table —
SoftDeletable's column while its default scope is on, Publishable's under `default_scope: true` —
matched by Arel attribute, not `unscope(where:)`'s any-table column name, with the association's
own predicates on them put back; app default scopes (tenant, discriminator, joined-table
same-named columns) still apply, and a limited association (has_one) ranks its reader's rows
first; `without(relation, columns)` is the same table-qualified peel), `FreshRead` (reads a cache key bypassing Rails' request-local cache; WebhookVerifiable's ownership reads; Idempotentable does its own private read), `VaryHeader` (the shared `Vary`
appender behind Localizable's
`Accept-Language` and Timezoneable's `Time-Zone`: appends, de-duplicates case-insensitively,
leaves a `Vary: *` response alone, and — because both concerns write Vary BEFORE the action —
seeds `Accept` itself whenever Rails' own `_set_vary_header` would have, since that only
fires while the header is still blank).
`lib/concerns_on_rails/railtie.rb` loads only when `Rails::Railtie` is defined — required by
`core.rb` too, so a directly required concern file (`require: false` hosts) gets it; an
`after_initialize` hook installs the filter for files required during or after boot (eager
load, `config/initializers`), extending every class's own `filter_attributes` copy.

### Test structure

Each spec recreates tables in a `before` block via `ActiveRecord::Schema.define` and drops
them in `after(:each)`. Model classes are defined inline (named classes are removed in the
`after`, or use anonymous `Class.new(TestModel)` to avoid const leakage). Controller specs
subclass `FakeController`; behaviors the fake structurally cannot reproduce
(`ActionController::Parameters`, `rescue_from` callback skipping) go through
`spec/support/integration_harness.rb`, which dispatches real `ActionController::Base`
actions via `Metal.action` + `Rack::MockRequest` (see
`spec/concerns/integration/regressions_1_22_spec.rb`). SimpleCov writes coverage to
`coverage/`.

Three harness rules exist because the suite reuses table and model names across files, and
older Rails lines cache both: `spec_helper` clears the AR schema cache and (on <= 6.1)
`ActiveSupport::Dependencies::Reference` before every example and after every `stub_const`,
and `TestModel.model_name` falls back to the table name so an anonymous `Class.new(TestModel)`
can render a validation error on 6.0. Tag an example/context `min_rails: "6.1"` when the
FEATURE is version gated (Sortable's `nulls:`, Aliasable's query side) — not to hide a bug.

### Runtime dependencies

- `actionpack` / `activerecord` / `activesupport` `>= 6.0, < 9` (component gems, not the
  full `rails` meta-gem; railties is dev-only for the Railtie spec). The floor was `>= 5.0`
  until the 6.0–8.1 CI matrix landed; Rails 5 cannot run on Ruby 3.2 (AR 5.2's own
  `create_table` breaks on Ruby 3 kwargs), so that claim was unreachable.
- `acts_as_list >= 0.7.5, < 2` (lazy-loaded with Sortable)
- `friendly_id ~> 5.4` (lazy-loaded with Sluggable)
- `permittable >= 0.8, < 1` (the extracted Permittable concern, resolved from rubygems.org; 0.8 is the floor so every host has monitor mode, `:json`, `nullable:`, field groups, the matchers, the generator and the OpenAPI export — 0.9+ needs Rails >= 6.1, so the Rails 6.0 line stays on 0.8)
- `idempotentable >= 0.1, < 1` (the extracted Idempotentable concern, resolved from rubygems.org; developed in ../idempotentable)
- Ruby `>= 3.2.0`

### Release process

Bump `lib/concerns_on_rails/version.rb`, the `Gemfile.lock` PATH pin, `CHANGELOG.md`,
`README.md` (TOC row + section + version pins — its omission is how Encryptable shipped
undocumented in 1.21), and the docs version (`docs/assets/js/concerns.js`) together;
create a GitHub Release tag and attach the built `.gem`.

CHANGELOG format (keep it short — one line per item, user-facing, no internals or audit ids):

```
## <version> (<YYYY-MM-DD>)

<one sentence: what this release is; bold "upgrade soon if …" when a shipped bug loses data or is a security hole>

### Upgrade notes        <- only what a user must act on or will notice; omit the section if empty

- **<Concern>:** <what changes for the app, one line>

### Added | Changed | Fixed   <- only the sections that apply, in this order

- **<Concern>:** <what was wrong / what now happens, one line>
```
