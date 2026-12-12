<!-- CHANGELOG.md -->

## Unreleased

Bug fixes from the 2026-12-02 and 2026-12-12 audits of 1.37.0. **Upgrade soon if you use Auditable** (a partial `select` could erase the audit trail).

### Upgrade notes

- **Expirable:** `extend_expiry!` with a zero or negative `by:` now raises ArgumentError (it used to expire the record without firing the expire hooks; use `expire!`/`expire_in!`).
- **Expirable/Schedulable/Publishable/SoftDeletable:** a time argument naming a day that does not exist (`"2026-02-30"`) now raises ArgumentError instead of rolling over to another day.

### Fixed

- **Auditable:** saving a record loaded with a `select` that omits the audit column erased the stored trail.
- **SoftDeletable:** `only_deleted.select(:id).destroy_all` purged incomplete records (counter caches not decremented, StaleObjectError with `lock_version`).
- **Paginatable:** a grouped relation whose GROUP BY names a select alias raised on the count.
- **Searchable:** a query with an interior NUL byte raised (500); `search` now matches nothing and `search_rank` ranks it last.
- **Duplicable:** a counter cache declared on an STI subclass of a copied child was not reset, so the copy double-counted.
- **Cacheable:** a `Date` `last_modified` raised on any `If-Modified-Since` request.
- **Hashable:** `regenerate_<field>!` used the field and settings of a later (or subclass) declaration instead of its own.
- **Expirable:** an infinite/NaN duration raises ArgumentError instead of FloatDomainError.
- **SoftDeletable:** after a relation/association `destroy_all` rolled back, a purged-then-restored record ran its `after_destroy_commit` callbacks on its next save.
- **Addressable:** with `fingerprint:`, saving a record loaded with a partial `select` raised MissingAttributeError.
- **Taggable:** `all_tags` ignored the relation's `order` + `limit`/`offset` and listed tags of the wrong rows; `all_tags`/`tag_counts` on a grouped relation ordered by an aggregate with a `limit` raised.
- **Auditable:** `audit_trail` returned the old trail after an in-place edit of the audit column.
- **Sortable:** `reposition!` on a relation joining a has_many left gaps in the positions and over-counted `missing: :raise`.
- **Duplicable:** a loaded has_many child marked deleted in memory only (unsaved) was left out of the copy.

## 1.37.0 (2026-11-27)

Idempotentable now ships as the standalone `idempotentable` gem; the include path is unchanged.

### Upgrade notes

- **Idempotentable:** ArgumentError messages now start with `Idempotentable:` instead of `ConcernsOnRails::Controllers::Idempotentable:`; update any spec or rescue that matches the old prefix.
- **Idempotentable:** the "no store configured" message now names `Idempotentable.store`; `ConcernsOnRails.setup { |c| c.cache_store }` still works as the fallback.
- **Idempotentable:** 1.37 defines a top-level `::Idempotentable` constant; an app with its own `Idempotentable` module/concern must rename it.

### Changed

- **Idempotentable:** extracted into the `idempotentable` gem (new runtime dependency, `>= 0.1, < 1`); `ConcernsOnRails::Controllers::Idempotentable` is an alias.

## 1.36.3 (2026-11-21)

Bug fixes from the 2026-11-21 audit of 1.36.2. **Upgrade soon if you run json 3.x** (Storable could erase data).

### Upgrade notes

- **Idempotentable:** a retry spanning the deploy whose payload has an Array gets 422, not the stored response.
- **Storable:** String-keyed key options (`"type" =>`, `"default" =>`) now take effect; they were silently ignored.
- **Auditable:** a non-UTF-8 String is stored as `"base64:<Base64>"` (it used to make the save raise).
- **Sluggable:** with `candidates:`, all-blank sources leave the slug nil (a NOT NULL slug column still gets a uuid).

### Fixed

- **Storable / Auditable:** under json 3.x a duplicate JSON key made the column read empty and the next save erase it.
- **Encryptable:** `reencrypt!` no longer discards unsaved edits; a `""` column default no longer raises or gets rotated.
- **Auditable:** tracking a binary column no longer raises `JSON::GeneratorError`.
- **CounterCacheable:** a rolled-back child create + parent save no longer leaves `lock_version` ahead (`StaleObjectError`).
- **Expirable:** `extend_expiry!(by: 86_400)` on a `date` column adds 1 day, not 86,400 days.
- **Lockable:** `unlock_expired` no longer clears a lock re-applied mid-batch; a deleted row unlocks to false.
- **WebhookVerifiable:** a delivery processed after a failed replay claim is now recorded, so its replay is rejected.
- **Cacheable:** `no_store` now survives `expires_in` / `fresh_when` and `rescue_from`-rendered errors.
- **Idempotentable:** a Hash and an Array of pairs no longer share a fingerprint; an invalid-UTF-8 key no longer 500s.
- **SoftDeletable:** `touch: false` `soft_delete!` / `restore!` work on a new record.
- **Storable:** a column with invalid UTF-8 reads `{}` instead of raising.
- **Taggable:** `tagged_with?` accepts an Array.
- **Hashable:** a rejected `hashable_by` re-declaration no longer leaves a broken config (nil tokens).
- **Specs:** 14 specs that could not fail now can.

## 1.36.2 (2026-11-16)

A correctness release following the 2026-11-15 audit of 1.36.1. It fixes 10 findings and repairs 9 specs that could
not fail; several change behaviour at the edges (stored decimals, Idempotentable claims, loaded `destroy_all`,
stale-instance Lockable writes). Read **Upgrading** first.

### Upgrading

- [ ] **Encryptable `type: :decimal`:** reads now honour the same bound as writes. A stored value with a decimal
  exponent beyond +-1000 (only writable before 1.36.0), or a stored Infinity/NaN, reads `nil`, like an undecryptable
  field. The ciphertext is left alone: `reencrypt!`/`reencrypt_all!` skip it (they used to write NULL over it, losing
  the data on key rotation) and a save of other fields never rewrites it. A presence or numericality validation on
  that field now fails for such a row even when only other fields change, and `needs_reencryption` keeps counting
  it: keep its key id in `previous_keys`, because dropping the key makes the ciphertext unrecoverable. Storable's
  `:decimal` read is unchanged. (DATA-2)
- [ ] **Idempotentable:** in-flight claim records carry a per-request `"token"`. A request that raises, throws or ends
  5xx releases the key only while it still holds its own claim (it used to delete unconditionally, wiping a retry's
  stored response once the slow request's `lock_ttl` had lapsed, so later retries ran the action again). A stored
  response is not written over an existing finished record; a request whose claim lapsed may overwrite another
  request's in-flight claim, so its successful response survives if that other request then fails. Ownership reads
  bypass Rails' request-local cache (`Support::FreshRead`): on Rails 7.0+ with a LocalCache store (Redis/Memcache
  `Rails.cache`), reading one's own expired claim from the local cache deleted the remote key. Claims written by a
  pre-1.36.2 process have no token and are left to expire (`lock_ttl`). When two requests with the same key but
  different payloads overlap, the one finishing first now owns the stored response (later replays of the other
  payload get the 422 mismatch). Known limit: read-then-delete and read-then-write are still two store round trips.
  (HTTP-1)
- [ ] **WebhookVerifiable `replay:`:** the replay-claim release reads through the same local-cache bypass.
- [ ] **Deprecatable `after_sunset: :gone`:** raises ("refusing to fail open") when the host has no response object
  and no `render_error`, instead of skipping the 410 and running the retired action. Rails controllers are
  unaffected. (HTTP-2)
- [ ] **CursorPaginatable:** `cursor_paginate_by per_page:` raises `ArgumentError` at class load for 0, a negative or
  a non-numeric value (a negative one used to 500 with "negative array size" on every request, 0 returned empty
  pages). `max_per_page` keeps "0 or negative = no cap". (PARAMS-1)
- [ ] **SoftDeletable `destroy_all` on a loaded relation or association:** live vs trashed is decided on the SAVED
  stamp, never the in-memory or overridden `deleted?`. A live row whose instance carries an unsaved stamp is now
  soft-deleted (it used to be skipped silently); a trashed row whose instance had the stamp cleared in memory is
  purged by a trash-scope relation (it used to be re-stamped). An already-destroyed instance in the loaded set is
  skipped (it used to raise `FrozenError` and roll the whole batch back) and is no longer in the association form's
  returned Array. A record loaded with a partial `select` that omits the stamp column raises
  `ActiveModel::MissingAttributeError` before anything is written, as the relation form already did. (STATE-1,
  STATE-2)
- [ ] **Lockable:** `register_failed_attempt!` and `lock_access!` on an instance that reads locked now check the row
  (one locking SELECT, adopting its state). If the row was unlocked meanwhile, the attempt is counted or the row is
  really locked, with hooks; before, nothing was counted and `lock_access!` returned true with the row unlocked.
  `lock_access!` returns false when the row has gone. (DATA-1)

### Fixed

- **Duplicable:** a HABTM copy is linked to fresh rows read in one query by the saved primary key, never to the
  original's in-memory records. `duplicate!` no longer writes the original's unsaved nested edits
  (`tags_attributes: [{id:, name:}]`) to the shared row; the original keeps its pending edits and saves them later.
  A linked row deleted meanwhile is dropped from the copy instead of raising. Known limit: saving the copy still
  validates the linked records (stock Rails for a new record), so a `before_validation` that rewrites a linked row's
  value still writes it, from the fresh instance and never the original's object. (GRAPH-1)
- **Normalizable / Sanitizable `on: :write`:** a record saved more than once inside a transaction that rolls back
  keeps the per-save transform records of all those saves (merged per field, the later save winning), so a retry
  never runs a non-idempotent Proc on its own output. Known limit: the stash is per record, not per transaction; a
  savepoint rolled back inside a transaction that commits behaves as before. (TRANS-1)
- **Controller Sortable:** on Rails 6.0, `?sort=<key>` on an `alias_attribute` key orders by the aliased column
  (it used to 500 with "no such column"). No change on 6.1+. (PARAMS-2)

### Docs

- **Throttleable:** documents that rate limiting fails open during a cache-store outage. Rails' Redis/Memcache stores
  swallow connection errors, the counter reads as 1 and nothing is throttled, with no log or event. Hosts that need
  fail-closed must wrap the store (or use one that raises). No code change. (HTTP-3)
- README, docs/concerns/*.md and CLAUDE.md updated for the behaviour changes above.

### Internal

- New support module `Support::FreshRead` (autoloaded; required directly by Idempotentable and WebhookVerifiable).
- Repaired specs that could not fail, each proven red against a broken lib line (M4-4 excepted): Addressable
  fingerprint stamp on `save(validate: false)` (M1-1), SoftDeletable cascade fast path under `touch: false` (M4-1),
  Stateable `transition_all` vs a `lock_version` bump (M4-2), Taggable LIKE-wildcard escaping decoys (M4-3), Sluggable
  duplicate-title uniqueness (M4-4), Paginatable counted-subquery conditions + STI (C2-1, C2-4), ContextualDestroy
  hard-context leak (STATE-T1), Sanitizable re-save idempotency (TRANS-T1), Searchable term cap (TRANS-T2). The two
  graph_1 Duplicable regression specs now assert the original's rows and pending changes.

## 1.36.1 (2026-11-14)

A documentation release with no change to the gem's code. Nothing to upgrade.

### Docs

- **WebhookVerifiable `replay:`:** spells out the trade-off of 1.36.0's HTTP-3 change. The claim is released whenever
  the action answers outside 2xx/3xx, so a handler that writes and THEN answers a 4xx (its own 409/410, say) runs again
  on the provider's retry or on a replay of a captured delivery. Answer 2xx once the delivery has been acted on, or
  make the handler idempotent (a unique index on the provider's delivery/event id). The raise path (`rescue_from`
  rendering a 4xx) already behaved this way before 1.36.0. README and docs/concerns/webhook-verifiable.md updated.

## 1.36.0 (2026-11-14)

A correctness and hardening release following the 2026-11-13 audit of 1.35.2. It fixes 17 findings; several change
behaviour at the edges (oversized decimals, hostile search input, stale-instance Lockable writes, webhook replay
claims). Read **Upgrading** first.

### Upgrading

- [ ] **Storable / Encryptable `type: :decimal`:** a String over 2,100 characters or with a written exponent beyond
  +-1000, an Integer past about 1,000 digits, and `"Infinity"`/`"NaN"`/`"1_000"` now cast to `nil` (Storable used to
  store them as strings). `where_<key>` raises its usual "not a valid :decimal value" ArgumentError for them. A
  BigDecimal handed in directly is bounded the same way. Stored data still reads as before; a Float keeps its shortest
  round-trip form, so stored values and blind-index digests are unchanged. Known limit: a BigDecimal with about 2,100+
  significant digits is stored, but its String echo through the writer reads `nil`. (TRANS-1)
- [ ] **Searchable `mode: :all`:** only the first `Searchable::MAX_TERMS` (32) distinct words of a query are used;
  repeats are dropped and later words are ignored (they used to each have to match). `:any` is unchanged. (TRANS-2)
- [ ] **Filterable on an `alias_attribute` field:** filters that were coerced loosely now fail closed like the real
  column (`?qty=5.5` on an aliased integer column was `stock = 5`). (PARAMS-1)
- [ ] **ErrorHandleable:** a `record_not_saved` 422 renders "Resource could not be saved" instead of the exception's
  raw message; read `details` (the record's `errors.full_messages`). Override `handle_record_not_saved` for the raw
  text. (HTTP-1)
- [ ] **Throttleable:** `throttled_response` raises when there is neither a response object nor a `render_error`,
  instead of returning nil and letting the throttled action run. (HTTP-2)
- [ ] **WebhookVerifiable `replay:`:** the claim is promoted to `replay_ttl:` only after a 2xx/3xx; a delivery
  answered with any other status no longer counts as seen. A custom replay store now receives a random hex token
  (not `1`) as the short-claim value, and the release deletes the claim only while it still holds that token.
  (HTTP-3, HTTP-4)
- [ ] **Lockable decides from the row, not the instance:** `reset_failed_attempts!` always issues one conditional
  UPDATE and raises on a `readonly!`/destroyed record even when the counter is 0; `unlock_access!` fires
  `before_unlock`/`after_unlock` only when the row was locked (whatever the instance says) and writes with an
  `update_all` rather than `update_columns`; `register_failed_attempt!` on an instance that went stale behind a
  concurrent lock adopts that lock and counter instead of incrementing (it returns the instance's own count), and
  one whose row lock has lapsed clears it and starts a new window at 1. (DATA-1, DATA-2, DATA-3)
- [ ] **Duplicable:** pending nested-attributes edits on an unloaded association now win over the stored rows (an
  edited child is copied with its new values, a built child is copied), and a HABTM copy re-links only persisted
  records. (GRAPH-1)
- **Not a change, documented:** `anonymize!` is not idempotent by design: it always re-applies every rule (a `:hash`
  pseudonym is re-hashed and hooks fire again); guard repeated jobs yourself (e.g. skip `anonymized?` records).
  `reposition!` renumbers only the rows its relation shows; rows hidden by a default scope (SoftDeletable trash) keep
  their positions and can collide once restored.

### Fixed

- **Storable / Encryptable: `type: :decimal` writers expanded a short exponent string into megabytes.**
  `"1e5000000"` stored a 5 MB value (Storable) or wrote a 6.6 MB ciphertext (Encryptable), and
  `where_<decimal key>("1e20000000")` took about 2.5 s. Both now cast through `Support::NumericOperand.bounded_decimal`.
  (TRANS-1, including Encryptable)
- **SoftDeletable: a rolled-back association or loaded-relation `destroy_all` left the caller's instances changed.**
  Records soft-deleted earlier in the call stayed `deleted?` while their row was live, so a retry `soft_delete!` wrote
  nothing. `Support::HookedWrite.restoring(records, klass)` now restores attributes, dirty tracking and identity (also
  a frozen purged instance). (STATE-1)
- **Searchable: `mode: :all` built one clause per word of an unbounded query.** A ~5 KB query hit SQLite's
  "Expression tree is too large" and a ranked one built a CASE per word. Words are deduplicated and capped at 32.
  (TRANS-2)
- **Filterable: an `alias_attribute` field skipped the enum / column-type / array lookups and Arel columns.**
  Numeric exactness, enum labels, date/time checks and the LIKE text-only guard now apply as on the real column; operator
  filters on an aliased column no longer fail with `no such column: <alias>` on Rails 6.0. (PARAMS-1)
- **ErrorHandleable: `RecordNotSaved`'s raw message was rendered to clients.** It could name a model class, a primary
  key or the gem's own module path (SoftDeletable cascade veto, BatchOps, ContextualDestroy). (HTTP-1)
- **Throttleable: failed open when the 429 could not be rendered.** (HTTP-2)
- **WebhookVerifiable: a 404/422 "not synced yet" answer, which providers retry, consumed the replay claim.** The retry
  then got 409 `webhook_replayed` for the full TTL. (HTTP-3)
- **WebhookVerifiable: a slow first request could delete a second request's replay claim.** (HTTP-4)
- **Lockable: `reset_failed_attempts!` decided from the instance's stale counter.** A successful login after
  concurrent failures left the row at 3. (DATA-1)
- **Lockable: `register_failed_attempt!` on an instance loaded before a concurrent lock kept counting.** (DATA-2)
- **Lockable: `unlock_access!` trusted the instance.** An instance loaded before a concurrent lock did not unlock it,
  one loaded before a concurrent unlock fired the hooks again, and under optimistic locking a stale `lock_version`
  made it write nothing while reporting success. (DATA-3)
- **Expirable: `extend_expiry!` on a `date` expiry column lost a day in a zone behind UTC.** It compared a Date to a
  TimeWithZone (UTC midnight); it now compares against today in `Time.zone`, as `expired?` does. (STATE-2)
- **Duplicable: an UNLOADED association's children were copied from the DB rows, honouring only `_destroy`.** A child
  edited through nested attributes kept its old values and a built child was dropped. A HABTM copy also handed an
  unsaved tag built on the original to the copy, which inserted it and stole it from the original on its next
  `save!`. (GRAPH-1)
- **Storable / Addressable: decode and resolved-country memos were keyed by the raw attribute String object.** An
  in-place edit (`record.settings.replace(...)`, `record.country.replace(...)`) returned the stale value. Both now key
  by a copy compared by value. (TRANS-S2)

### Internal

- Found by the 2026-11-13 audit of 1.35.2 (`docs/agent-work/audits/2026-11-13-v1.35.2/`). One further finding
  (DATA-S, `reencrypt_all!` stopping at an undecryptable row under `raise_on_decrypt_error`) is intended fail-loud
  behaviour and was left as is.
- Sanitizable's two timing specs compare in-process ratios (10x input vs a same-size baseline) instead of absolute
  seconds, so they no longer flake under machine load. (#206)
- README test-suite count updated to 3,937 examples on the default Rails line (3,868 on Rails 6.0).

## 1.35.2 (2026-11-13)

A test-coverage release with no change to the gem's behaviour. Nothing to upgrade.

### Internal

- New specs for lines no example executed: Sequenceable `reset: :month`, Duplicable loaded `has_one`
  (marked for destruction, fallback row), Auditable `Date`/`Symbol` values, Idempotentable fingerprints for
  Array/Integer/Symbol leaves, `TimeValue` with `DateTime`, Hashable unique-retry exhaustion, the macro-time
  `ArgumentError` guards of Cacheable, Deprecatable, Paginatable, Throttleable and Tokenizable, Stateable's
  retired-method stub, and SoftDeletable `destroy_all` on a loaded relation/association holding a record that
  cannot be soft-deleted. (#207)
- SimpleCov now starts before the gem loads, so the loader files are measured. Line coverage 98.81% -> 99.05%.
- Storable: removed an unreachable `when Hash` branch in the private `storable_decode`. (#207)
- README test-suite count updated to 3,870 examples.

## 1.35.1 (2026-11-12)

A maintenance release with no change to the gem's code. Nothing to upgrade.

### Internal

- Dev/test lockfile moves to the Rails 8.1.4.1 security patch gems (actionpack, activerecord, activesupport,
  railties) and permittable 0.14.0. The gemspec dependency ranges are unchanged. (#204, replaces #198–#202)
- Docs site: a responsive layout for small screens and a new brand logo. (#205)
- README test-suite count updated to 3,851 examples.

## 1.35.0 (2026-11-09)

A small correctness release following the 2026-10-29 audit: it fixes the 3 findings the 1.34.0 release left open
(DATA-S2, PARAMS-S2, TRANS-S4). Two of them change behaviour. Read **Upgrading** first.

### Upgrading

- [ ] **Paginatable, a relation you already limited or offset:** `paginated(Player.order(score: :desc).limit(10))`
  now pages INSIDE that window: `X-Total-Count`, `X-Total-Pages` and `pagination_meta` describe the rows the relation
  returns (`max(0, min(limit, rows - offset))`) and the pages slice them. A "top 10, 3 per page" relation has a total
  of 10, pages 1-3 hold 3 rows and page 4 holds 1; later pages are empty. Before, your LIMIT/OFFSET was replaced by the
  page's own and stripped from the COUNT, so the total was the whole table and page 4+ served rows beyond your window.
  A relation without `limit`/`offset` is unchanged. If you relied on the old reading (a LIMIT used as "a big batch"
  while paging the whole table), drop the `.limit(...)`/`.offset(...)` before `paginated`. (PARAMS-S2)
- [ ] **CursorPaginatable, a relation you already limited or offset:** `cursor_paginated` / `cursor_pagination_meta`
  raise `ArgumentError` for a relation carrying `limit`/`offset`. Before, the per_page + 1 probe replaced your LIMIT
  and the walk ran to the end of the table (OFFSET has no meaning under a keyset WHERE). Drop them, or page the window
  with Paginatable. (PARAMS-S2)
- [ ] **Internal constants removed:** `Searchable::EDGE_SPACE` and `Taggable::EDGE_SPACE` no longer exist (they were
  never public API); `Normalizable::EDGE_SPACE` stays. Use `ConcernsOnRails::Support::EdgeSpace` if you referenced
  them. (TRANS-S4)

### Fixed

- **Tokenizable / Hashable / Sequenceable / Sortable: a create halted by a later `before_create` (`throw :abort`)
  inside a caller's transaction left the drawn value on the record.** `Support::GeneratedValues::Revertible` restored
  the token/hash/sequence number/position only from `rolledback!`, which never runs when `save` returns false inside a
  joined transaction (Rails swallows the Rollback). A retried `save` re-used a value that was never inserted; for
  Sequenceable that is a number another row may have taken meanwhile, so a duplicate or `RecordNotUnique`. `Revertible`
  now also restores the recorded values the moment the create callbacks halt, inside or outside a transaction.
  (DATA-S2)
- **Paginatable / CursorPaginatable: a caller's LIMIT/OFFSET.** See Upgrading: Paginatable pages inside the window by
  combining the windows arithmetically on the caller's own relation (no derived table, so `eager_load`/`includes`,
  STI, `readonly` and `strict_loading` behave as in Rails); CursorPaginatable refuses it. (PARAMS-S2)
- **Normalizable / Searchable / Taggable / Monetizable: edge-whitespace stripping was ~1 microsecond per character.**
  A long interior run of spaces made `gsub(/\A[[:space:]\0]+|[[:space:]\0]+\z/, "")` cost over 1 s of CPU per MB of
  untrusted input (a 1 MB `"a" + " " * N + "b"` query parameter). Each edge is now stripped with one anchored match
  through `Support::EdgeSpace`, linear and byte-identical in result. `TimeValue.names_year?` (verb time arguments such
  as `expire!`/`publish_at!`) answers false for a String over 128 bytes before running its trailing-comment regex,
  which `Date._parse` refuses anyway (the result was already false). (TRANS-S4)

### Known issues (not fixed in this release)
- CounterCacheable: a parent destroyed inside the same rolled-back transaction keeps the
  mirrored counter/lock_version in memory.
- Aliasable: eager-loading an alias together with its source in one query loads each child twice.
- Encryptable: on the pre-7.1 Marshal format, a record whose field has a per-field Proc `key:`
  cannot be `Marshal.dump`ed (`Rails.cache`).
- CursorPaginatable: on PostgreSQL, a page ending on a timestamp stored as `'infinity'` now mints
  its cursor (it used to be a 500), but the next page answers 400 — the walk cannot step past it.
- Normalizable / Sanitizable: on an unvalidated (`update_attribute`) save that is halted and retried, with TWO
  transforms on one column where the SECOND (not Normalizable) rewrites the first's output, Sanitizable's own record
  holds only the first's output, so a validated retry re-sanitizes.
- Sluggable `history: true` + `scope:`: friendly_id's history finder ignores scope, so after a record moves scope its
  stale history slug can still match `Model.where(scope).friendly.find(old_slug)`. This is stock friendly_id
  behaviour; the gem does not change it. (GRAPH-5)

## 1.34.0 (2026-10-29)

A correctness release: it fixes the 43 bugs proven by the 2026-10-29 audit of 1.33.0. Some fixes change behaviour,
and five configurations that used to be silently broken now raise at class load. Read **Upgrading** first.

### Upgrading

**Class-load (boot) raises for configurations that were silently broken.**

- [ ] **CounterCacheable, composite keys:** `counter_cacheable_by` raises `ArgumentError` for a `belongs_to` with a
  composite `foreign_key:` (`[:shop_id, :order_id]`), a composite association primary key or `query_constraints:`
  (Rails 7.1+), as it does for a polymorphic one. It was accepted, never counted the children and made
  `recount_counter_caches!` raise invalid SQL. Count on a single-column key instead. A model-level
  `query_constraints` must be declared before `counter_cacheable_by`. (GRAPH-2)
- [ ] **CursorPaginatable, `predicate: :row`:** `predicate: :row` with a mixed-direction `order:` or `order_presets:`
  entry raises `ArgumentError` at class load (also when a later re-declaration combines with an inherited one), and a
  per-call `cursor_paginated(order:)` with mixed directions raises before page 1. This includes a nullable ordering
  column, which used to fall back to the OR-expansion silently. Switch to `predicate: :auto` (it falls back to the
  OR-expansion for mixed directions) or make the directions uniform. (PARAMS-4)
- [ ] **Stateable, event named `transition`:** a transition event whose (affixed) name is `transition` raises
  `ArgumentError` at the macro. It generated a `transition!` that always raised from the generic
  `before_/after_transition` hooks. Rename the event or use `prefix:`/`suffix:`. (STATE-6)
- [ ] **Authorizable, `require_role`:** `require_role` with an empty list (`require_role []`, `[[]]`) or a nil/blank
  role (`require_role ENV["ADMIN_ROLE"]&.to_sym` unset) raises `ArgumentError` at class load; a blank role used to
  admit actors whose role is `""` or nil. (HTTP-2)
- [ ] **Encryptable, per-field `key:`:** a DECLARED per-field `key:` that resolves to nil or `""` (a Proc over a
  credential that is not there yet, an explicit `key: nil`, an eagerly nil `ENV["X"]` / credential) is a missing key:
  it raises `MissingKeyError` naming the field on write, read and blind-index lookup (or leaves the value plaintext
  under `on_missing_key: :passthrough`) instead of silently encrypting under the global key. Only an OMITTED `key:`
  uses the gem-level key. `key:` must be a String or respond to `call`; `key: false`, `key: 123` or `key: :sym` raises
  `ArgumentError` at the macro. Rows already written under the global key are NOT repaired by `reencrypt_all!`
  (it skips per-field fields); they fail to decrypt under the field key. For each such row, decrypt the raw column
  value with the global key (`ConcernsOnRails::Support::Encryptor.decrypt(raw, key: <global key material>,
  salt: ConcernsOnRails.encryption.key_derivation_salt)`; read `raw` with `<field>_ciphertext`, since the model's
  reader raises for such rows), then write the plaintext back through the model while the field key resolves, so it
  is re-sealed under the field key.
  Rows left plaintext under `:passthrough` only need a plain re-save once the key resolves. (DATA-2)

**Behaviour changes.**

- [ ] **Normalizable / Sanitizable / Taggable / Addressable:** Normalizable no longer re-normalizes a later transform's
  output at `before_save`, so with Normalizable included BEFORE a Sanitizable/Taggable/Addressable rule on the same
  column its rule no longer gets "the last word" (`squish` then `strip` on: :write stores `" a  b"` where it stored
  `"a b"`). Include Normalizable AFTER the other transform to normalize its output. (TRANS-2)
- [ ] **Taggable:** with a self-overlapping delimiter (`"--"`, `"||"`, `" | "`) a tag is trimmed of a trailing part
  that is the start of the delimiter, and of a leading part that is the end of it: `"a-"` becomes `"a"` and `"-b"`
  becomes `"b"` under `"--"`. Delimiters that do not overlap themselves are unaffected. Stored tags with a leading
  straddling part are not migrated; `Model.normalize_tags!` repairs them. (TRANS-4)
- [ ] **Paginatable / Includable:** re-declaring `paginate_by` or `includable` in a subclass changes only what it
  passes; every omitted option now keeps its inherited value (before it reset to the gem default, for example a
  parent `max_per_page: 20` became 200). A subclass that relied on the reset must pass the option explicitly.
  For `includable` the association list still replaces the parent's, and an inherited `default:` path the new list no
  longer contains is dropped with a stderr warning at class load. (PARAMS-2)
- [ ] **Filterable, `_null`:** `?<field>_null=` and `?field[null]=` read only `true/false/1/0/t/f/yes/no`
  (case-insensitive) or a real boolean; any other NON-BLANK value (`maybe`, `on`, `off`, `nope`) matches nothing
  instead of being read as `IS NULL` (`off` used to be `IS NOT NULL`). A blank value is skipped as before, and
  surrounding whitespace is ignored. (PARAMS-6)
- [ ] **Filterable, encrypted columns:** on an `encryptable` column equality and `in` go through the blind index and every
  other operator (`not`, `not_in`, `gt`, `gte`, `lt`, `lte`, `contains`, `starts_with`) fails closed (`none`); a field
  without a blind index fails closed for every operator but `null`. Add `blind_index: true` to filter an encrypted
  field by equality. (PARAMS-1)
- [ ] **Filterable, `with:` lambdas:** a lambda declared with a `type:` receives no Array/Hash/Parameters value; such a
  value fails the filter closed (`none`) for every `type:`. (PARAMS-S4)
- [ ] **Filterable, float columns:** a decimal literal that a double does not read back as (more digits than a Float
  keeps, e.g. `0.1000000000000000000001`) equals nothing and compares as the largest double at or below it. (PARAMS-8)
- [ ] **Paginatable / CursorPaginatable, `page` / `per_page`:** read as exact whole numbers (`1e3` is 1000, `2e0` is 2);
  a fractional (`2.9`), trailing-garbage (`10abc`) or unreadable value falls back to the default instead of its
  leading digits, and a value beyond 100 digits falls back to the default instead of clamping. (PARAMS-7)
- [ ] **CursorPaginatable, SQLite:** a hand-made cursor whose String boundary carries a NUL byte is accepted on SQLite
  (it cannot be told from a minted one) instead of answering `InvalidCursor`. (PARAMS-5)
- [ ] **Publishable:** `unpublish!` on a stored draft (blank saved column; false/NULL on a boolean) is a no-op like
  `publish!`: it returns `true`, writes nothing and fires no `before/after_unpublish`. A scheduled row is still
  cleared with the hooks. (STATE-5)
- [ ] **SoftDeletable:** `soft_delete!`/`restore!` decide "already done" from the SAVED stamp. Assigning the stamp
  without saving no longer makes the verb return `true` while writing nothing: it writes, fires the hooks and cascades.
  A no-op verb now saves OTHER pending changes (previously dropped; a validation can make it return `false`). (STATE-12)
- [ ] **Expirable:** `expire_in!(nil)` and `extend_expiry!(by: nil)` (anything but an `ActiveSupport::Duration` or a
  `Numeric`) raise the concern's `ArgumentError` instead of a bare `TypeError`; an object that merely responds to
  `to_i` is refused too. (STATE-10)
- [ ] **Expirable, `date` columns:** `expire_in!(15.minutes)` on a `date` column writes today's date, so it now fires the
  hooks, because the record is `expired?` (unchanged for UTC process zones). (STATE-2)
- [ ] **Anonymizable:** `anonymize!` returns `false` (no `after_anonymize`) when its UPDATE reached no row, and
  `anonymize_all!` no longer counts such a row. (STATE-9)
- [ ] **Lockable:** `register_failed_attempt!` on a `readonly!` or destroyed record raises before incrementing, so
  nothing is written; an already-locked record still just answers the count. (DATA-4)
- [ ] **Monetizable:** the writer casts an amount the cents column cannot hold to `nil`, like other oversized input
  (a 4-byte integer column overflows at about 21.4 million units). (TRANS-S3)
- [ ] **Authorizable:** the default denial `message:` follows the status: 404 renders ErrorHandleable's exact
  "Resource not found", 401 "Unauthorized", anything else "Forbidden". A `status: :not_found` / `:unauthorized` rule
  without `message:` changes its body message and the `authorization_denied` payload's `message`; an explicit
  `message:` still wins. (HTTP-1)
- [ ] **Authorizable, `require_role`:** Array arguments are flattened, so `require_role %i[admin editor]` and
  `require_role ADMIN_ROLES` work (they used to deny everyone). (HTTP-2)
- [ ] **Timezoneable:** responses gain `Vary: Time-Zone` whenever the `Time-Zone` header source is on (default; no longer
  only with `response_header:`) and `Vary: Cookie` whenever the cookie source is on. New `vary:` option (default
  true; `vary: false` opts out). `response_header:` now controls only `X-Time-Zone`. (HTTP-3)
- [ ] **ErrorHandleable:** the RecordNotDestroyed 422 renders "Resource could not be deleted" instead of Rails'
  "Failed to destroy <Model> with id=<id>"; the record's `errors.full_messages` still ride as `details`. The
  `message` of that 422 and of the `handled_error` payload changed. (HTTP-4)
- [ ] **Respondable / ErrorEnvelope, status symbols:** on Rack >= 3.1 without Rails 8.1's own rewrite (Rails
  7.1/7.2/8.0) the gem renders the renamed symbol (`:unprocessable_content`, ...), so `rendered[:status]` is Rack
  dependent; specs asserting `:unprocessable_entity` should compare to `ErrorEnvelope.renderable_status(:unprocessable_entity)`.
  An app's OWN `render_error` override still receives the raw `:unprocessable_entity`; one that calls `render` with
  it logs Rack's deprecation on Rack >= 3.1. (HTTP-5)
- [ ] **SecureHeadable, `:hsts`:** the `:hsts` preset is skipped when `Rails.application.config.force_ssl` is on (read
  per request), so Rails' own HSTS (`config.ssl_options[:hsts]`) is no longer overridden by the preset's one-year
  value. A custom `"Strict-Transport-Security"` pair with a different value is still sent. (HTTP-6)
- [ ] **SecureHeadable, header names:** names compare case-insensitively: a lower-case custom
  `"strict-transport-security"` is withheld over plain HTTP, and a lower-case pair beside a preset
  (`"x-frame-options"` + `:deny_frame`) is ONE header (later value wins, first-registered spelling kept), written
  under the spelling the response already carries. (HTTP-7)
- [ ] **SoftDeletable:** after an association `destroy_all` the association cache is reset rather than marked
  loaded-and-empty, so a `default_scope: false` / `-> { with_deleted }` association still shows its soft-deleted rows
  on the next read (and `size`); one extra query on the next read. (STATE-4)
- [ ] **Batch verbs, partial `select`:** every `*_all` verb and a SoftDeletable relation `destroy_all` over a relation
  with a partial `select` load whole rows (`table.*` is added; computed aliases a HAVING/ORDER reads stay; joins and
  wheres kept) instead of raising `MissingAttributeError`. Accepted limits: a joined-table column, a Rails 7.1+ Hash
  select or a comma-joined String repeating a column beside the star can still repeat `id` in the DISTINCT key
  subquery on PostgreSQL/MySQL; a direct `BatchOps.each_record` caller selecting without the primary key still
  gets nil ids. (STATE-7)
- [ ] **Stateable, `transition_all`:** a record failing validation raises `ActiveRecord::RecordNotSaved` (carrying the
  record; batch rolled back as before) instead of `RecordInvalid`; rescue `RecordNotSaved`. Another record's failed
  `save!` inside a hook still propagates as `RecordInvalid`. The single `<event>!` still raises `RecordInvalid`.
  (STATE-8)
- [ ] **Sequenceable, `period_column:`:** a row numbered before a switch to a custom `period_column:` (NULL there)
  formats (`formatted_<field>`, `sequenceable_period_time`) in its `created_at` period instead of today's. (GRAPH-1)
- [ ] **Sluggable, `history: true` + `scope:`:** moving a record into a scope where another record's friendly_id history
  holds its slug regenerates the slug (it raised `RecordNotUnique` or took over the old URL). (GRAPH-5)
- [ ] **Duplicable:** a child or has_one target marked for destruction (`_destroy`, `mark_for_destruction`) is no longer
  copied. (GRAPH-6)
- [ ] **Legacy aliases:** a racing first reference to a top-level alias (`ConcernsOnRails::Sluggable`) no longer prints
  "already initialized constant". (GRAPH-4)


### Fixed

- **Lockable**: `register_failed_attempt!`, `lock_access!`, `unlock_by_token`, the lapsed-lock clear and the lost-claim
  adoption read no longer raise `ArgumentError` on a composite primary key (Rails 7.1+); every site addresses its row
  through `Support::PrimaryKey`. (DATA-1)
- **Tokenizable**: `consume_<field>` no longer raises `ArgumentError` on a composite primary key. (DATA-1)
- **Lockable**: `register_failed_attempt!` on a `readonly!` (or destroyed) record raises `ReadOnlyRecord` /
  `ActiveRecordError` before incrementing; it used to increment in SQL and then raise from `lock_access!`, leaving the
  row at max attempts and unlocked. (DATA-4)
- **Tokenizable / Lockable**: `authenticate_by_<field>` / `consume_<field>` and `unlock_by_token` answer `nil`, without
  a query, for a token holding a NUL byte (`?token=%00`); on PostgreSQL they raised (the driver refuses NUL in a bound
  parameter). Uses `Support::ScalarParam.nul_free?` like Filterable. (DATA-3)
- **Encryptable**: a per-field `key:` that resolves to nil or `""` (a Proc over a missing credential, an explicit
  `key: nil`, an eagerly nil `ENV[...]`) no longer falls back to the global key. It raises `MissingKeyError` naming
  the field on write, read and blind-index lookup/refresh, or stays plaintext under `on_missing_key: :passthrough`;
  `key:` must be a String or callable (`ArgumentError` otherwise). It used to seal a key_id-0 envelope under the
  global key that the field key could not decrypt later. (DATA-2)
- **Authorizable**: the default denial `message:` follows the status (404 "Resource not found", 401 "Unauthorized",
  else "Forbidden"), so a 404 denial is no longer distinguishable from ErrorHandleable's own 404. (HTTP-1)
- **Authorizable**: `require_role` flattens Array arguments (`require_role %i[admin editor]` used to deny everyone) and
  refuses an empty list or a nil/blank role at class load. (HTTP-2)
- **SecureHeadable**: the `:hsts` preset is skipped under `config.force_ssl`, so it no longer overrides Rails' own HSTS
  header. (HTTP-6)
- **SecureHeadable**: header names compare case-insensitively, so a lower-case custom pair beside a preset (or Rails'
  default `X-Frame-Options` on Rails < 7.1) is one header, not two conflicting ones. (HTTP-7)
- **SoftDeletable**: `really_delete!`, `is_really_deleted?` and the trashed-row purge guard no longer raise on a
  composite primary key. (STATE-3)
- **SoftDeletable**: `soft_delete!`/`restore!` read the SAVED stamp instead of the unsaved in-memory one; they used to
  return `true` while writing nothing (no hooks, no cascade) after the stamp was assigned unsaved. `restore!` cascades
  by the saved stamp. (STATE-12)
- **Sortable**: `reposition!` works on a composite primary key (Rails 7.1+). Ids are `[shop_id, id]` tuples (a record
  is accepted too), cast per column and written one UPDATE each inside the transaction; a malformed tuple raises
  `ArgumentError` before any write. A simple key keeps the single CASE UPDATE. It raised `TypeError: can't quote
  Array`. (GRAPH-3)
- **CounterCacheable**: a composite-key `belongs_to` is refused at the macro (see Upgrading); it was accepted and never
  counted. (GRAPH-2)
- **Expirable**: `time_until_expiry` no longer raises `TypeError` on a `date` column with a future date. It agrees with
  `expired?` (0 when expired, today counts, in `Time.zone`), otherwise measures to the start of the date in
  `Time.zone`, and is clamped at 0. Also fixes today's date in a zone ahead of UTC answering a positive duration
  while `expired?` was true. (STATE-1)
- **Expirable**: `expire!` / `expire_in!` on a `date` column fire `before/after_expire` exactly when the written value
  makes the record `expired?`, whatever the process TZ (`Date#to_time` used `ENV["TZ"]` and skipped the hooks for
  hours a day). A blank time (`nil`, `""`, `false`) for `expire!`/`expire_all` is cast through the column like a given
  time (today's `Date` on a `date` column; `expire_all(nil)` writes it). (STATE-2)
- **Expirable**: `expire_in!(nil)` and `extend_expiry!(by: nil)` raise the concern's `ArgumentError`
  (shared `expirable_check_duration!`). (STATE-10)
- **Publishable**: `unpublish!` on a draft is idempotent like `publish!`; `unpublish_all` already skipped such rows, so
  verb and batch now agree. (STATE-5)
- **Anonymizable**: the erasing UPDATE's result is honoured; a row deleted (or unwritable under optimistic locking)
  between load and UPDATE is not counted, and `anonymize!` returns `false` instead of raising from the reload.
  (STATE-9)
- **HookedWrite** (every hooked verb: `publish!`, `activate!`, `expire!`, `soft_delete!`, Stateable `<event>!`, ...): a
  veto on a NEW record inside a caller's transaction left it `persisted?` with no id; the next `save` ran
  `UPDATE ... WHERE id IS NULL`, returned `true` and wrote no row (`StaleObjectError` with `lock_version`). The
  identity (`new_record?`, `destroyed?`, `previously_new_record?`, id) is now snapshotted and restored for new records
  too. Rails 6.0 never showed the bug; 6.1 through 8.1 did. (STATE-11)
- **Storable / Auditable**: a PostgreSQL `jsonb` column and an `attribute :x, :json` override over a text column are
  handed the Hash/Array instead of a JSON string scalar, so `where_<key>(v)` matches and `where_<key>(nil)` no longer
  matches every row. One shared `Support::NativeJson.column?` backs both. (TRANS-1)
- **Normalizable**: no longer re-normalizes a later transform's output at `before_save`: `normalizable :title, with:
  :titleize` plus `sanitizable :title, with: :strip, on: :write` stored `"A &Lt; B"` for a validated `"A &lt; B"`, and
  an entity-decoding rule could store live markup in a `:strip` column. Every transform records what it wrote
  (`Support::TransformBackstop.wrote`) and the settle step skips a field still holding it. (TRANS-2)
- **Normalizable / Sanitizable**: a save halted by a later `before_save` (or rolled back by `RecordNotUnique`), then
  retried on the same record, no longer re-runs a non-idempotent rule on its own output (`"a!"` no longer becomes
  `"a!!"`, `"Tom &amp; Jerry"` no longer `"Tom &amp;amp; Jerry"`), `update_attribute` saves included. The per-save
  records are dropped after a successful save, kept across a rollback, and dup/clone no longer share them. (TRANS-3)
- **Taggable**: a tag ending with the start of a self-overlapping delimiter, or starting with its end (`["a-", "b"]`
  under `"--"` read back as `["a", "-b"]`), is trimmed when cleaned; `tag_list=`/`add_tags` clean an Array item by item instead of joining and
  re-splitting. (TRANS-4)
- **Monetizable**: `price = "1e18"` on an integer cents column casts to `nil` (checked against the column type's own
  range) instead of a value whose save raised `ActiveModel::RangeError`. (TRANS-S3)
- **Paginatable / Includable**: `paginate_by` and `includable` re-declared in a subclass keep every omitted option
  (an UNSET sentinel, as `cursor_paginate_by`); `paginate_by style:` re-derives both param paths, explicit
  `page_param:`/`per_page_param:` still win; `includable` `fields:`/`default:`/`strategy:` inherit when omitted
  (`default: nil` / `fields: {}` clear them). (PARAMS-2)
- **Paginatable**: a grouped relation with a `HAVING` on a select alias no longer raises `StatementInvalid`
  (SQLite/MySQL); it is counted as a subquery that keeps its select list. A grouped relation with no `HAVING` or no
  select list keeps the plain `COUNT ... GROUP BY`. (PARAMS-3)
- **CursorPaginatable**: `predicate: :row` with mixed directions is refused at the macro (see Upgrading); page 1
  minted a cursor and every page-2 request answered 500. (PARAMS-4)
- **CursorPaginatable**: on SQLite a row whose String ordering value holds a NUL byte no longer ends the walk with a
  400 on its own cursor; the boundary goes into the keyset WHERE as `CAST(X'<hex>' AS TEXT)`, which assumes a UTF-8
  SQLite database (Rails' default). MySQL already accepted it; PostgreSQL still answers `InvalidCursor`. (PARAMS-5)
- **Paginatable / CursorPaginatable**: `page` / `per_page` are read as exact whole numbers through
  `Support::NumericOperand` instead of `String#to_i` (`?per_page=1e3` was 1, `?per_page=10abc` was 10); a non-whole
  JSON Float falls back too. (PARAMS-7)
- **Filterable**: `?<field>_null=` reads only an explicit true/false spelling; any other non-blank value matches
  nothing (see Upgrading). (PARAMS-6)
- **Filterable**: Encryptable-aware (`Support::EncryptedLookup.rule`), `alias_attribute` followed: equality and `in` use
  the blind index, `not`/`not_in`/`gt`/`gte`/`lt`/`lte`/`contains`/`starts_with` fail closed. `?ssn_not=123` used to
  return the excluded row and `=`/`in`/`contains` silently matched nothing. `null` keeps working on an encrypted
  column. A nil member of an Array operand is dropped. (PARAMS-1)
- **Filterable**: a Float-column operand is no longer rounded to the nearest double and treated as exact;
  `?score_gt=0.1000000000000000000001` keeps a stored 0.1. A literal the double keeps (`0.1`) stays exact. (PARAMS-8)
- **Filterable**: a `with:` lambda declared with a `type:` fails closed on an Array/Hash/Parameters value instead of
  receiving a cast one (`?flag[]=0` was `true`). (PARAMS-S4)
- **Authorizable**: the default `message:` follows the denial status (404 "Resource not found", the shared
  `Support::ErrorEnvelope::NOT_FOUND_MESSAGE`; 401 "Unauthorized"; else "Forbidden"), stored resolved at declaration so
  the instrumentation payload carries it. `require_role` flattens its arguments and raises on an empty, nil or blank
  role. (HTTP-1, HTTP-2)
- **ErrorHandleable**: the RecordNotDestroyed 422 no longer leaks the model class name and primary key. (HTTP-4)
- **Timezoneable**: `Vary: Time-Zone` / `Vary: Cookie` are appended (via `Support::VaryHeader`; `Vary: *` left alone)
  even when the request carries no `Time-Zone` header; `vary: false` opts out. (HTTP-3)
- **Respondable / ErrorEnvelope**: the envelope and inline branches no longer log "Status code :unprocessable_entity is
  deprecated" on Rack >= 3.1; `ErrorEnvelope.renderable_status` renames only when the running Rack dropped the old
  name (Rack < 3.1 keeps it). (HTTP-5)
- **SecureHeadable**: `:hsts` yields to `force_ssl`; header names merge case-insensitively through
  `SecureHeadable.merge_headers` (no more two conflicting `X-Frame-Options` lines on Rails < 7.1). (HTTP-6, HTTP-7)
- **SoftDeletable**: association `destroy_all` resets the association cache instead of `loaded!`-empty. (STATE-4)
- **BatchOps / SoftDeletable**: `BatchOps.full_rows(relation)` (used by `BatchOps.run` and the relation `destroy_all`)
  adds the model's own star to a partial select; `limited_keys` keeps the own-table star first and drops only plain
  own-table columns from a DISTINCT key subquery. (STATE-7)
- **Stateable**: an event named `transition` is refused at the macro (STATE-6); `transition_all` raises
  `RecordNotSaved` for its own invalid record and propagates another record's `RecordInvalid` (STATE-8).
- **Sequenceable**: legacy rows (NULL custom `period_column:`) format in their `created_at` period; `period_time` /
  `base_time` take the field. (GRAPH-1)
- **Sluggable**: a `history: true` + `scope:` move treats another record's history slug in the new scope as taken.
  (GRAPH-5)
- **Duplicable**: records marked for destruction are skipped, loaded or not, has_one included. (GRAPH-6)
- **Legacy aliases**: `const_missing` resolution is serialized by a reentrant Monitor. (GRAPH-4)


### Known issues (not fixed in this release)
- CounterCacheable: a parent destroyed inside the same rolled-back transaction keeps the
  mirrored counter/lock_version in memory.
- Aliasable: eager-loading an alias together with its source in one query loads each child twice.
- Encryptable: on the pre-7.1 Marshal format, a record whose field has a per-field Proc `key:`
  cannot be `Marshal.dump`ed (`Rails.cache`).
- CursorPaginatable: on PostgreSQL, a page ending on a timestamp stored as `'infinity'` now mints
  its cursor (it used to be a 500), but the next page answers 400 — the walk cannot step past it.
- Normalizable / Sanitizable: on an unvalidated (`update_attribute`) save that is halted and retried, with TWO
  transforms on one column where the SECOND (not Normalizable) rewrites the first's output, Sanitizable's own record
  holds only the first's output, so a validated retry re-sanitizes.
- Sluggable `history: true` + `scope:`: friendly_id's history finder ignores scope, so after a record moves scope its
  stale history slug can still match `Model.where(scope).friendly.find(old_slug)`. This is stock friendly_id
  behaviour; the gem does not change it. (GRAPH-5)


## 1.33.0 (2026-10-18)

A correctness release: it fixes the 66 bugs proven by the 2026-10 audit of 1.32.1. Some fixes change
behaviour, and several configurations that used to be silently broken now raise at class load. Read
**Upgrading** first.

### Upgrading

**Class-load (boot) raises for configurations that were silently broken.** Each of these raised nothing
before and misbehaved at run time; an app that boots today may fail to boot after upgrading.

- [ ] **Encryptable, uniqueness:** a uniqueness validation over an encrypted field (or an encrypted `scope:`
  column) raises `ArgumentError`. It always passed and saved duplicates. Use `where_<field>` with a unique
  index, or `blind_index: true`. (#187)
- [ ] **Encryptable, `serialize`/`normalizes`:** declared on the field before `encryptable` raises
  (`serialize` on Rails 6.1+, `normalizes` on 7.1+). Declare `encryptable` first. (#188)
- [ ] **Encryptable, DB default:** a non-empty database default on an encrypted column raises. Drop it with the
  `change_column_default` named in the message (only `NULL` or `""` are allowed). (#136)
- [ ] **Encryptable, scope columns:** an `encryptable` column as a Sequenceable `scope:`, a Sluggable/friendly_id
  scope column or a Sortable `scope:` raises, in either order. Scope by an unencrypted column (a foreign key, a
  plaintext copy). (#189)
- [ ] **Monetizable, marks:** `separator:` equal to `delimiter:` (the usual slip is `separator: ","` alone, since
  the default delimiter is also `","`), or empty with `precision:` above 0, raises, at the macro and for
  per-call `formatted_` overrides. A `precision: 0` field with `delimiter: "."` (IDR / VND / CLP) now raises
  too: pass `separator: ","`. (#158)
- [ ] **Addressable, `default_country:`:** a value that resolves to no ISO country raises; a valid name or alpha-3
  is stored as its alpha-2 code. Fix typos and unknown values. (#174)
- [ ] **Shared affixed names:** two concerns that generate the same affixed predicate or scope name (for example
  `prefix: :term` on Expirable and Activatable) raise at the macro. Give them distinct affixes. (#184)
- [ ] **Sortable (controller):** `direction:` other than `asc`/`desc` (any case) raises (`:dsc`, `nil`). `"DESC"`
  used to sort ascending. (#165)
- [ ] **Sequenceable, `period_column:`:** the macro refuses a missing, non-date or `:updated_at` column. Under `reset:` it also refuses a subclass that restates its parent's visible format with a different `period_column:`, because the two series would print the same numbers. Declare the option on the declaring class, or in an `assign:`-only re-declaration. (#191)

**Behaviour changes.**

- [ ] **SoftDeletable `destroy_all`:** on a relation or association it is now a contextual soft delete
  (`where(...).destroy_all`, `destroy_by`, `in_batches.destroy_all`, `post.comments.destroy_all`); only the
  bare class form did before, and the scoped forms hard-deleted. Live rows are soft-deleted through
  `soft_delete!`. Already-trashed rows are purged for real only when reached through that model's own trash
  scopes (`only_deleted`, `soft_deleted`, `with_deleted`, `deleted_within`), fixed at call start; every other
  relation leaves the trash alone. A purge also purges the record's trashed `cascade:` children, of any stamp,
  ignoring the association's limit; a vetoed child skips its parent on a relation but raises on an
  association. A restored row is re-checked before its purge. Rails' own `has_many :through` maintenance stays
  a hard delete. Escape hatches: `really_destroy_all` to hard-delete on purpose, or `soft_deletable_by ...,
  relation_destroy_all: :hard` for the old behaviour of the scoped forms. Destroy callbacks no longer run for
  live rows (`before/after_soft_delete` run instead), and `touch: true` runs validations and update callbacks;
  a failing row raises `RecordNotSaved` and rolls the batch back. (#169)
- [ ] **Batch verbs on STI tables** (`publish_all`/`unpublish_all`, `soft_delete_all`/`restore_all`, `expire_all`,
  `activate_all`/`deactivate_all`, `unlock_expired`) always stream per record, so subclass hooks and validations
  run; slower on large tables. `self.inheritance_column = nil` keeps the single `UPDATE`. (#185)
- [ ] **Batch verbs with sibling bookkeeping:** on a model with a CounterCacheable rule using `if:`, or Auditable
  tracking a column the verb writes, they take the per-record path instead of the single `UPDATE`. (#154)
- [ ] **Publishable/Activatable:** `publish!` on a published record, `activate!` on an active one and
  `deactivate!` on an inactive one are no-ops (return `true`, no stamp, no hooks). Use `publish_at!` to re-stamp. (#146)
- [ ] **Expirable:** `expire!`/`expire_all` never push an expiry later. Use `expire_in!` or `extend_expiry!` to set a
  later one. (#141)
- [ ] **Authorizable:** the denial envelope `code` follows `status:`: `"unauthorized"` for 401, `"not_found"` for
  404, `"forbidden"` otherwise. Clients matching on `forbidden` need updating. (#145)
- [ ] **Respondable:** a `Vary` in `headers:` is appended to the existing `Vary` instead of replacing it; a
  caller's `Vary: *` still replaces. (#160)
- [ ] **ErrorHandleable:** a malformed query string renders the JSON 400 `bad_request` envelope instead of Rails'
  HTML 400 page. `handle_errors except: :bad_request` restores propagation. (#155)
- [ ] **Encryptable/Auditable:** the blind index and the audit trail are captured at the write boundary, after
  every `before_*` callback, so your own callbacks see them as loaded; the new values are in place from
  `after_save`. (#172)
- [ ] **Anonymizable:** `Model.anonymize_all!` also erases SoftDeletable's trash and Publishable's unpublished rows
  under `default_scope: true`. Call it on a relation to limit it. (#171)
- [ ] **Storable:** a key with `type:` reads its `default:` cast through that type (uncastable reads `nil`); keys
  without `type:` and `:json` defaults return the default as written. (#130)
- [ ] **Filterable:** enum comparisons use labels (#163) and an unknown enum label matches nothing (#168);
  `type: :datetime` reads a zone-less operand in `Time.zone` or `ActiveRecord.default_timezone`, no longer the
  server's system zone (#170); an operand with a NUL byte matches nothing (#152).
- [ ] **Searchable:** `ranked:` search on a `DISTINCT` relation is returned unranked; order it yourself. (#135)
- [ ] **Sluggable:** clearing the slug source keeps the existing slug instead of a uuid. (#151)
- [ ] **Monetizable:** with `precision:` omitted and a power-of-ten `subunit_to_unit:` of 1000 or more, output
  prints more decimals (3 for `1000`, 4 for `10_000`). Pass `precision:` to pin it. (#180)
- [ ] **Normalizable:** `:url` turns `//HOST/path` into `https://host/path`, and a host-less `/path` is returned
  stripped as `/path`. (#177)
- [ ] **Timezoneable:** `Time.zone` is always restored after the action, also for the current zone. (#192)
- [ ] **Duplicable:** a copy of a Sortable record takes a fresh list position instead of the original's. (#166)
- [ ] **Sanitizable `on: :write`:** a persisted field the save does not change is no longer re-sanitized;
  `sanitize_all!` remains the repair tool. (#148)
- [ ] **CursorPaginatable:** a numeric cursor boundary the column cannot hold is an `InvalidCursor` 400, not an
  empty page (#182); a cursor minted for a `time` column is now the stored time of day, old cursors still
  decode on Rails 7.0+ (#183); binary boundaries travel as Base64 (#162). Cursors minted before the upgrade
  are not all safe: on Rails 6.0/6.1 an old `time` cursor repeats its boundary row once (#183), and an old
  cursor on an ASCII-only binary column may be reinterpreted once (#162). The next cursor is in the new form.

### Added
- **Sequenceable**: `period_column:` (default `:created_at`) names the datetime column a `reset:` period is cut
  from. With `assign: :manual`, `period_column: :finalized_at` numbers a draft in the period it is finalized in
  instead of the one it was drafted in; `assign_<field>!` stamps the column when blank. The MAX range, the
  period token and `sequenceable_period_time` all read it. (#191)
- **SoftDeletable**: `soft_deletable_by ..., relation_destroy_all: :hard` restores ActiveRecord's own hard
  delete for the relation and association forms of `destroy_all`. (#169)

### Changed
- **Addressable**: `default_country:` is canonicalized like a country value (name, alpha-3 or alpha-2) and
  stored as its alpha-2 code. A value that resolves to no ISO country raises `ArgumentError` when the macro
  runs; `default_country: "USA"` or `"Canada"` used to silently disable postal, state and fingerprint matching
  for every blank-country record. (#174)
- **Authorizable**: the denial's envelope `code` follows its `status:`: `"unauthorized"` for 401, `"not_found"`
  for 404, `"forbidden"` for 403 and anything else (it was always `"forbidden"`). A `status: :not_found`
  concealment rule now renders exactly what ErrorHandleable's missing-record 404 renders. The
  `authorization_denied(status:, message:)` override signature is unchanged. (#145)
- **Anonymizable**: `Model.anonymize_all!` called on the model itself also erases the rows the gem's own default
  scopes hide: SoftDeletable's trash and Publishable's unpublished rows under `default_scope: true`. The
  application's own default scopes (a tenant, a discriminator) still apply. Called on a relation, an
  association or inside `scoping`, it still erases exactly that relation. (#171)
- **Batch verbs (Publishable / SoftDeletable / Expirable / Activatable / Lockable)**: on an STI table (a
  present `inheritance_column` that is a real column) `publish_all`/`unpublish_all`,
  `soft_delete_all`/`restore_all`, `expire_all`, `activate_all`/`deactivate_all` and `unlock_expired` always
  stream per record instead of one `UPDATE`, so a subclass's overridden hooks, validations and re-declared
  options apply. A model with `self.inheritance_column = nil` keeps the single `UPDATE`. (#185)
- **Concerns sharing affixed names**: declaring two concerns that generate the same affixed predicate or scope
  name (for example `prefix: :term` on Expirable and Activatable) raises `ArgumentError` at the macro. Before,
  the second silently replaced the first's `term_active?` and `.term_active`. Unaffixed concerns that share plain
  names are unchanged. (#184)
- **Encryptable**: a non-empty database default on an encrypted column is refused (`ArgumentError` at
  declaration, with the `change_column_default` that drops it). Any default other than `NULL` or `""` is
  plaintext that can never decrypt, so every `Model.new` raised `DecryptionError`. Skipped while the schema is
  unreachable. (#136)
- **Encryptable**: a uniqueness validation over an encrypted field (or an encrypted `scope:` column), declared
  before or after `encryptable`, raises `ArgumentError` at class load. Before, it always passed and duplicates
  were saved. Uniqueness on plain columns is unchanged. (#187)
- **Encryptable**: `serialize` or `normalizes` declared on the same field before `encryptable` raises
  `ArgumentError` at class load (Rails 6.1+ for `serialize`, 7.1+ for `normalizes`). Declare `encryptable` first.
  Before, `encryptable` silently dropped the earlier decoration. Rails 6.0 serialize-first declarations are
  unchanged. (#188)
- **Encryptable / Sequenceable / Sluggable / Sortable**: an `encryptable` column can no longer be a Sequenceable
  `scope:`, a Sluggable/friendly_id scope column (an association's foreign key and multi-column scopes
  included) or a Sortable (acts_as_list) `scope:`; declaring one raises `ArgumentError` from either order.
  Scoped queries compared ciphertext and matched no row. Scope by an unencrypted column instead. (#189)
- **CursorPaginatable**: a numeric cursor boundary the column cannot hold (beyond its precision or range, finer
  than its scale, non-numeric or not valid UTF-8, over 100 characters, or with an exponent beyond +-1000) is an
  `InvalidCursor`, which renders the documented 400. Before, it silently ended the walk with an empty 200. (#182)
- **Expirable**: expiring never pushes an existing expiry later. `expire_all(time)` writes only rows whose expiry
  is unset or later than `time`, and the count is the rows actually written. `expire!(time)` on a record whose
  saved expiry is already at or before `time` returns `true`, writes nothing and fires no hook. To set a later
  expiry, use `expire_in!` or `extend_expiry!`. (#141)
- **Filterable**: `type: :datetime` reads a zone-less operand exactly as the target column would: in `Time.zone`
  on a zone-aware column, in `ActiveRecord.default_timezone` otherwise. A `with:` lambda under `type: :datetime`
  receives the value in `Time.zone` while `time_zone_aware_attributes` is on, else in `default_timezone`.
  `type: :date` / `:time` use ActiveRecord's own types. Results used to depend on the server's `ENV["TZ"]`. (#170)
- **Monetizable**: raises `ArgumentError` when `separator:` equals `delimiter:` or is empty while `precision:` is
  above 0, at the macro and for per-call `formatted_` overrides. `formatted_price` used to print `"EUR1,234,56"`,
  which the writer read back as `nil`. This includes `precision: 0` fields whose marks are equal (IDR / VND /
  CLP with `delimiter: "."`); pass `separator: ","`. (#158)
- **Monetizable**: with `precision:` omitted it follows a power-of-ten `subunit_to_unit:`, with at least 2
  decimals: 3 for `1000` (KWD, BHD, OMR, TND, JOD), 4 for `10_000`, so `formatted_price` round-trips. Output for
  `100`, `10`, `1` and non-power-of-ten subunits is unchanged, an explicit `precision:` is used as given, and a
  per-call `subunit_to_unit:` override gets its own default. (#180)
- **Publishable / Activatable**: `publish!` on a published record, `activate!` on an active one and
  `deactivate!` on an inactive one are no-ops: they return `true`, stamp nothing and fire no hook. "Already"
  means the saved state of a stored record with no unsaved change to the column; a no-op that finds other
  pending changes saves them. `publish_at!` still re-stamps, `deactivate!` still writes `false` over `NULL`, and
  `toggle_active!` is unchanged. (#146)
- **Sanitizable** `on: :write` no longer re-runs the writer on a persisted record's field that the save does
  not change, so a non-idempotent `Proc` writer no longer compounds on every save. An unrelated save no longer
  "repairs" a row written around the callbacks; `sanitize_all!` remains the repair tool. (#148)
- **Searchable**: `ranked:` search on a `DISTINCT` relation is returned unranked, like a grouped relation,
  instead of ordering by a rank expression outside the SELECT list (rejected by PostgreSQL and MySQL 5.7.5+).
  The relation's own ORDER BY is kept. (#135)
- **Sluggable**: clearing the slug source (`nil`, a blank string, or a value that normalizes to nothing such as
  `"!!!"`) keeps the existing slug instead of replacing it with friendly_id's uuid fallback. The fallback still
  applies to a record with no slug yet. (#151)
- **SoftDeletable**: `destroy_all` is a contextual soft delete on a relation and on an association too, as
  documented (`Model.where(...).destroy_all`, `Model.destroy_by(...)`, `in_batches.destroy_all`,
  `post.comments.destroy_all`). The scoped forms used to reach ActiveRecord's own `destroy_all` and hard-delete.
  A live record is soft-deleted through `soft_delete!` (hooks and `cascade:` run; `RecordNotSaved` and rollback
  on failure). A record already soft-deleted is purged only when reached through that model's own trash scopes
  (`only_deleted` / `soft_deleted` / `with_deleted` / `deleted_within`), fixed at call start; any other
  relation leaves the trash alone. A purge also purges the record's trashed `cascade:` children, of any stamp,
  ignoring the association's limit. A vetoed child skips its parent on a relation but raises on an association
  (`RecordNotDestroyed`). A restored row is re-checked before its purge. Rails' `has_many :through`
  maintenance stays a hard delete, as do `dependent: :destroy`, `assoc.destroy(c)`, `replace` and nested
  `_destroy`; instance `destroy` is unchanged. The relation and association forms return the records acted on
  (the class form still returns the count). The `relation_destroy_all: :hard` option restores the old behaviour.
  See **Upgrading**. (#169)
- **Sortable** (controller): `sortable_by`'s `direction:` is case-insensitive, and any other value (`:dsc`, `nil`)
  raises `ArgumentError` at class load, as CursorPaginatable does. It used to be silently coerced to `:asc`. (#165)

### Fixed
- **Addressable**: `normalize_country:` recognizes `"UK"`, `"Great Britain"`, `"United States of America"`, ISO's
  official short names (`"Viet Nam"`, `"Russian Federation"`, `"Republic of Korea"`), former names (`"Czech
  Republic"`) and accent-free spellings; `default_country:` (see Changed) uses the same lookup. (#174, #175)
- **Addressable**: stamps the `fingerprint:` column in a prepended `validate` callback (after every
  `before_validation`, ahead of the app's own validations) as well as in `before_save`, so a uniqueness
  validation on the column no longer accepts duplicates or judges an update against the old address. (#173)
- **Addressable**: `same_address_as?` accepts a digest String as well as a record, matching `with_address`. (#181)
- **Auditable** (with **Encryptable**): changes are captured at the write boundary, after every `before_*`
  callback, so the trail records the values actually written; a field set or rewritten by a later callback is no
  longer missing or stale, and a change a callback reverted no longer leaves a phantom entry. An audited
  blind-index column records the refreshed digest. (#172)
- **Batch verbs** (`expire_all`, `activate_all`, `deactivate_all`, `unpublish_all`, SoftDeletable's): select their
  rows by their own predicates, so a sibling concern owning the public `.active` or `.published` name can no
  longer make `expire_all` overwrite long-expired rows and skip live ones. (#184)
- **Batch verbs** (Publishable / Expirable / Activatable): take their per-record path on a model with a
  CounterCacheable rule using `if:`, or Auditable tracking a column the verb writes; the single-`UPDATE` fast
  path used to leave the counter and the audit trail behind. Plain models keep the single `UPDATE`. (#154)
- **Cacheable**: `stale_resource?` on an Array (or other non-relation collection) no longer answers 500 on Rails
  7.0+ when a member has no `updated_at` or a nil one. Only an `ActiveRecord::Relation` takes the SQL-aggregate
  branch; other collections use their newest non-nil member timestamp (none: ETag only). (#132)
- **CounterCacheable**: a parent with optimistic locking whose counted child hangs off a `has_one ...,
  dependent: :destroy` can be destroyed again; the child's decrement no longer bumps the parent's
  `lock_version`. A has_one replacement still gets its count. (#149)
- **CursorPaginatable**: a cursor whose String boundary is not valid UTF-8, or carries a NUL byte, is the
  documented `InvalidCursor` 400 instead of a 500. MySQL adapters, which store a NUL, still accept it. (#144)
- **CursorPaginatable**: paginates tables with a binary primary key or a binary ordering column; a binary
  boundary travels in the cursor as strict Base64 (invalid Base64 is an `InvalidCursor` 400). `JSON.generate`
  used to raise on every page with a next page. (#162)
- **CursorPaginatable**: a `time` ordering column with fractional seconds no longer loops forever on Rails
  6.0/6.1. A `time` boundary is now its stored time of day (`"10:30:15.500000"`, in `default_timezone`); cursors
  minted in the old form still decode on Rails 7.0+. (#183)
- **Duplicable**: `duplicate!` re-reads `lock_version` with the counter columns, for the copy and every nested
  Duplicable copy, so the returned copy of an optimistically locked record saves again. (#143)
- **Duplicable**: a top-level copy of a Sortable (acts_as_list) record takes a fresh list position, placed per
  `add_new_at:`, instead of the original's. A deep-copied child keeps its position only when its list is scoped
  by the copied association's foreign key; a child in a shared list is blanked and appended. `use_acts_as_list:
  false` keeps the copied position. (#166)
- **Encryptable / Anonymizable / Stateable / Activatable**: composite primary keys (Rails 7.1+) work in
  `reencrypt!` / `reencrypt_all!`, in `anonymize!` under optimistic locking, and in the row lock behind Stateable
  `lock: true` and Activatable `toggle_active!`. (#138)
- **Encryptable**: `<field>_ciphertext`, `<field>_encrypted?`, `<field>_key_id` and `reencrypt!` read the envelope
  the record loaded or wrote, also after an assignment that leaves the value unchanged. (#150)
- **Encryptable**: an in-place edit of a decrypted String (`<<`, `gsub!`, `squish!`) is a change and is saved;
  dirty checks decrypt the stored value to compare plaintext, so an unchanged re-save is still not re-encrypted. (#156)
- **Encryptable**: the blind index is refreshed at the write boundary, after every `before_save` /
  `before_create` / `before_update` callback, so it is the digest of the value actually stored and `find_by_<field>`
  no longer misses a row whose field a later callback rewrote. (#172)
- **ErrorHandleable**: a malformed query string (bad %-escape, invalid UTF-8) renders the documented 400
  `bad_request` envelope (or problem document) instead of Rails' HTML 400 page. A private `process_action` hands
  that one exception to the handler chain. (#155)
- **ErrorHandleable**: `handled_error.concerns_on_rails` and `on_handled_error` report the exception the handler
  was matched on (the wrapper's `#cause`), not the wrapper's class. (#193)
- **Expirable / Schedulable / Publishable**: on a `date` column the instance predicates (`current?`,
  `upcoming?`, `expired?`, `active_at?`, `overlaps?`, `active?`, `published?`, `scheduled?`) agree with their
  scopes outside UTC, comparing against the date in `Time.zone`. Datetime columns are untouched. (#140)
- **Filterable**: compares an `enum` column by label (`?status_gte=review` is `status >= 1`); on an integer-backed
  enum any other operand is read as a number. Every label comparison used to come back empty, and a numeric
  operand raised `ArgumentError` on Rails 6.0/6.1. An unknown label matches nothing. (#163)
- **Filterable**: an unknown `enum` label in equality or `in` (`?status=drfat`) matches nothing instead of the
  rows with no status (Rails 7.0+ emitted `IS NULL`). An explicit `nil` member keeps its `IS NULL` meaning. (#168)
- **Filterable**: an operand containing a NUL byte matches nothing instead of a `StatementInvalid` 500 (SQLite,
  PostgreSQL). Binary columns are exempt. (#152)
- **Filterable / Sortable** (controller): `filtered` and `sorted` accept a bare model class (`filtered(Article)`),
  as Paginatable and CursorPaginatable already did; a class used to raise `NoMethodError`. (#164)
- **Localizable**: the `Accept-Language` lookup truncates each tag one subtag at a time (RFC 4647 section 3.4), so
  `zh-Hant-TW` matches an available `zh-Hant` before `zh`, and `sr-Latn-RS` matches `:sr_Latn` before `:sr`. (#167)
- **Maskable / Sanitizable**: `masked_attributes` / `sanitized_attributes` skip a declared field that a partial
  `select` did not load instead of raising `ActiveModel::MissingAttributeError`. (#178)
- **Monetizable**: no longer reads a leading `0` digit group as grouped thousands: `"0,500"` in a default
  `","` field is `nil` rather than 500.00, and `"0.500"` reads as 0.5 in a `delimiter: "."` field. Formatted
  output still round-trips. (#179)
- **Normalizable / Sanitizable / Taggable / Addressable**: a rule no longer runs twice when `valid?` precedes
  `save` (a non-idempotent Proc runs once per save, also when Normalizable and a Sanitizable `on: :write` rule share
  a column), and `reload` forgets the earlier validation. The `before_save` backstops (saves that skip validation)
  run in the same order as the `before_validation` passes through one shared prepended dispatcher, so two
  transforms on one column store the same value on every save path. (#176)
- **Normalizable**: `:url` canonicalizes a protocol-relative `//HOST/path` to `https://host/path`; a host-less
  `/path` comes back stripped rather than as `https:///path`. (#177)
- **Paginatable**: counts a relation whose select list is written with DISTINCT (`select("DISTINCT category")`,
  `DISTINCT ON (...)`) as its distinct rows, fixing `X-Total-Count` / `X-Total-Pages` and `Link rel="last"`. (#161)
- **Publishable**: `unpublish!` and `unpublish_all` write `false` into a boolean publish column instead of
  `NULL`, which raised `NotNullViolation` on `null: false` columns. Timestamp columns are still cleared. (#139)
- **Respondable**: a `Vary` passed in `render_success` / `render_created`'s `headers:` is appended to the existing
  `Vary` (de-duplicated case-insensitively, `Vary: *` left alone) instead of replacing it, which dropped
  Localizable's `Accept-Language` and Timezoneable's `Time-Zone`. A caller's `Vary: *` still replaces. (#160)
- **Sanitizable**: no longer raises `NameError: uninitialized constant Rails::HTML4` on rails-html-sanitizer
  older than 1.6. The sanitizer namespace is feature-detected: HTML5 when available, else HTML4, else the gem's
  `Rails::Html` sanitizers. (#133)
- **SecureHeadable**: `content_security_policy_for(report_only: false)` enforces over a parent controller's or
  `config.content_security_policy_report_only`'s report-only flag. `report_only:` is now `true` / `false` /
  `:inherit`; the default `:inherit` leaves the inherited flag as before, and anything else raises
  `ArgumentError`. (#137)
- **Sequenceable / Duplicable**: a duplicated record is numbered in its own `reset:` period (the copy used to
  inherit the original's memoized "now"); Duplicable blanks a custom `period_column:`. (#191)
- **Sequenceable / Tokenizable / Hashable / Sortable**: a number, token, code or list position generated on create
  no longer survives a failed INSERT; a create that rolls back puts the generated columns back, so
  `UniqueRetry.with_retries { record.save! }` draws a fresh value. Values you supplied are kept. (#190)
- **Sluggable**: an explicitly assigned blank slug (`""` or `nil`) is built from the source in the same save
  instead of stored as is; a non-blank assigned slug still wins. (#131)
- **Sluggable**: `scope: [:account_id, :locale]` (friendly_id's multi-column scope) no longer raises
  `NoMethodError` at class load; every scope column is validated and slugs are unique per combination. (#157)
- **SoftDeletable**: `really_delete!` marks the instance destroyed (`destroyed?` true, `persisted?` false)
  before freezing it. (#134)
- **SoftDeletable / Publishable**: merging a soft-deletable model's relation into another model's no longer strips
  the OUTER model's own `deleted_at IS NULL`. The default scope records no `unscope`, and the named scopes unscope
  the column on their own table only (Rails 6.1+; on 6.0 a merged named scope still leaks). (#186)
- **Stateable**: `transition_all` on a `lock: true` model checks each guard under its row lock, so a row another
  process moved is skipped instead of aborting the whole batch with `InvalidTransition`. (#147)
- **Stateable**: a base-class `transition_all` on an STI table judges each record by its own class's declaration:
  subclass rows without the event are skipped (no `NoMethodError`) and rows a subclass's wider `from:` accepts
  are transitioned. New public reader `stateable_transition_config(event)`. (#153)
- **Storable**: a key that declares `type:` reads its `default:` back cast through that type (`default: "false"`
  on a `:boolean` key used to read the truthy String). An uncastable default reads `nil`; `:json` defaults and
  untyped keys return the default as written. (#130)
- **Timezoneable**: `Time.zone` is restored after every action, also when the resolved zone is already the
  current one; a `Time.zone = ...` made in the action no longer leaks to the next request. (#192)
- **Tokenizable**: `authenticate_by_<field>` / `consume_<field>` answer `nil` for a value that is not a String or
  Integer (a Hash from `?token[a]=b`, an Array) instead of raising `TypeError`. (#142)

### Internal
- Dev lock: permittable bumped to 0.11. (#159)
- New `Support::TransformBackstop`: one shared prepended `before_save` dispatcher for Normalizable, Sanitizable,
  Taggable and Addressable. (#176)
- New `Support::ScalarParam.nul_free?` (NUL-byte operand check used by Filterable). (#152)

## 1.32.1 (2026-10-08)

A bug-fix release from a six-angle audit of 1.32.0 — data and encryption, state and counters,
scopes and batch verbs, field transforms, request params, HTTP policy. Every finding was
reproduced by a failing spec before it was fixed, and every fix ships with a regression spec;
the batch then went through an adversarial review round. No new concerns, no new options and
no migrations. A few fixes now raise where the gem used to misbehave silently — read
**Changed** first. 2827 examples, 0 failures (2795 on Rails 6.0).

### Changed
- **Encryptable: Lockable's `unlock_token:` cannot be `encryptable`** (`ArgumentError` at
  declaration, either order). The token is minted, claimed and cleared by callback-skipping
  SQL keyed on the column value, so an encrypted token was never found: every unlock link was
  dead. Keep it a plain column — it is random, single-use and cleared with the lock.
- **Monetizable: an `encryptable` cents column is refused** (`ArgumentError`, either order):
  `sum_`/`average_`/`minimum_`/`maximum_` ran SQL aggregates over ciphertext.
- **Auditable: `audited_changes_since` reads its argument in `Time.zone`** — a `Date` is
  midnight in `Time.zone`, a zone-less String is read in `Time.zone` (not the server's system
  zone), and a String that names no time raises `ArgumentError` (`"junk"` used to mean June 1).
- **Encryptable: blind indexes refresh in `before_create`/`before_update`**, after every
  `before_save`, instead of in an include-time `before_save`. An app `before_save` that rewrites
  the field (`self.email = email.downcase`) is now fingerprinted as stored, and a new row always
  refreshes every indexed field, so a copy (`dup`, Duplicable's `reset:`) no longer keeps its
  original's digest. Rows written by such a callback before this release keep a stale digest
  until re-saved with a change.

### Fixed
- **Encryptable**: decrypted text reads back as UTF-8 (binary only when the bytes are not valid
  UTF-8). Non-ASCII values compared unequal to what was written after a reload, were dirty on
  every reassignment, and `reencrypt!` fingerprinted different bytes under a `downcase`
  `expression:`, so rotated rows could no longer be found.
- **Encryptable**: an empty-String column default (`text null: false, default: ""`) reads as
  `""` instead of raising `DecryptionError` on every new record.
- **Encryptable**: `find_by_<field>` / `where_<field>` / `<field>_fingerprint` run the lookup
  value through the field's Normalizable rule and its Rails 7.1+ `normalizes`, as Rails' own
  finders do.
- **Storable**: a `:float` key given `"Infinity"`/`"NaN"` casts to nil instead of raising
  `JSON::GeneratorError` (a 500 from a form field).
- **SoftDeletable**: `without_deleted.really_destroy_all` (and any relation repeating the
  default `deleted_at IS NULL`) no longer hard-deletes the trash, and `without_deleted.restore_all`
  no longer restores it: only the default scope's own predicate is peeled off.
- **`*_all` batch verbs** (`Support::BatchOps`) roll the whole batch back inside a caller's
  transaction too: the batch runs in its own savepoint, so a caller rescuing the
  `RecordNotSaved` no longer commits the records written before the failing one.
- **Sluggable**: a record moved to another `scope:` value whose slug that scope already holds
  rebuilds it against the new scope instead of duplicating it; a slug that is free there is kept.
- **Sortable**: the position acts_as_list assigns in `before_create` is reported through
  `Support::GeneratedValues`, so an Auditable model tracking it records it on create.
- **CounterCacheable**: a save that changes a row's STI type (`becomes!`, `update!(type:)`)
  judges the old state under the old type's rule and the new state under the new type's, and
  destroy uses the persisted type's rule — the live counter no longer drifts from
  `recount_counter_caches!`.
- **Stateable `lock: true` / Activatable `toggle_active!`**: the reload under the row lock keeps
  a loaded `belongs_to` parent whose foreign key it didn't change, so CounterCacheable's mirror
  reaches the caller's parent instead of leaving it to raise `StaleObjectError`.
- **Stateable**: `transition_all` no longer skips rows already in the target state when the
  event's `from:` lists that state (a declared self-transition).
- **Lockable**: `attempts_remaining` returns the full `max_attempts` once a lock has lapsed
  (`unlock_in`), instead of 0 on an unlocked account.
- **Sanitizable** `on: :write`, **Taggable** and **Addressable** also normalize in a prepended
  `before_save` backstop (Normalizable's pattern), so `update_attribute` / `save(validate: false)`
  no longer store raw markup, un-normalized tags or un-normalized address parts. A validated
  save stores exactly what it stored before (the backstop never re-runs a rule on a value
  validation already accepted).
- **Maskable / Sanitizable**: `as_json(masked: true)` / `as_json(sanitized: true)` carry the flag
  through every nested `include:` level, so a grandchild reached through a model without the
  concern is no longer serialized raw.
- **Masker `:email`** fails closed (full mask) unless the value is exactly one address, so a
  second address in a list is no longer revealed.
- **Monetizable**: a `Rational` amount converts (`Rational(1999, 100)` → 1999 cents) instead of
  being stored as nil.
- **Searchable / Taggable**: queries and tags are trimmed (and `mode: :all` split) on Unicode
  whitespace — a no-break or ideographic space no longer becomes part of the LIKE pattern or a
  distinct tag.
- **Filterable**: a nested-array param (`?name[][]=a&name[][]=b`) is ignored instead of raising
  a `TypeError` 500; a JSON-body number on a date/datetime column — compared, in equality,
  `in`/`not_in`, or handed to a `type: :date` lambda — matches nothing instead of being bound raw
  (a 500 on PostgreSQL); a date/time operand longer than 128 characters no longer raises
  `Date._parse`'s `ArgumentError` (a 500) on Rails 6.0–7.0 and is answered as 7.1+ answers it.
- **Paginatable**: a number where a nested page Hash belongs (`{"page": 2}` under
  `style: :jsonapi`) falls back to the defaults instead of a `TypeError` 500.
- **CursorPaginatable**: a page ending on a stored ±Infinity/NaN float no longer raises
  `JSON::GeneratorError` on every request — the boundary is minted as a string and walked
  correctly on PostgreSQL and SQLite; a tampered number/boolean for a date/time boundary, or an
  over-long date String on Rails 6.0–7.0, is an `InvalidCursor` (400), not a decoded position
  or a 500.
- **Paginatable / CursorPaginatable**: `Link` header URLs are percent-encoded inside `<…>`, so a
  crafted request path can no longer inject extra Link entries.
- **Throttleable**: the first-hit seed is written `raw: true` (to any store whose `write` takes
  options), so a memcached `Rails.cache` on Rails 6.0–7.0 enforces the limit again (every later
  `increment` returned nil and the 429 never fired).
- **Timezoneable**: a `Time-Zone` header or `time_zone` cookie that is not valid UTF-8 is ignored
  instead of raising a 500 (persistently, for the cookie); the `available:` allow-list matches by
  zone, not spelling, so `America/New_York` matches an allow-listed `Eastern Time (US & Canada)`.
- **Cacheable**: per-call `stale_resource?(r, extras: [...])` downgrades `Cache-Control` to
  `private`, like a Vary-less `etag_with` source, so a CDN no longer serves one caller's
  representation to the next.
- **Localizable**: `Accept-Language: pt-BR` (and `?locale=pt-br`) selects an available `:pt_BR`;
  `-` and `_` are one separator (an exact spelling still wins).

### Known issues (not fixed in this release)
- CounterCacheable: a parent destroyed inside the same rolled-back transaction keeps the
  mirrored counter/lock_version in memory.
- Aliasable: eager-loading an alias together with its source in one query loads each child twice.
- Encryptable: on the pre-7.1 Marshal format, a record whose field has a per-field Proc `key:`
  cannot be `Marshal.dump`ed (`Rails.cache`).
- CursorPaginatable: on PostgreSQL, a page ending on a timestamp stored as `'infinity'` now mints
  its cursor (it used to be a 500), but the next page answers 400 — the walk cannot step past it.

## 1.32.0 (2026-10-07)

A dependency release (#127): the `permittable` floor rises to `>= 0.8`, and the Permittable docs
are rewritten against permittable 0.10. It is a minor release because hosts still on permittable
0.1–0.7 must upgrade it (the same rule as the Rails floor raise in 1.29.0). No code change, no
new concerns and no migrations. 2723 examples, 0 failures, green on PostgreSQL, MySQL and every
Rails line from 6.0 to 8.1.

### Changed
- **`permittable` dependency floor raised from `~> 0.1` to `>= 0.8, < 1`.** The Permittable
  documentation (README section and docs page) was rewritten against permittable 0.10 — monitor
  mode, `:json` fields, `nullable:`, `message:`/I18n copy, `format:` presets, field groups,
  RFC 9457 output, the type-checking drift guard, the `permittable:generate`/`:audit`/`:openapi`
  tasks, RSpec matchers and standalone contracts — and the old pin let a host resolve a 0.x that
  had none of it. 0.8 is the floor because it is the newest line that still supports Rails 6.0
  (0.9+ requires ActiveSupport >= 6.1), so the 6.0 CI line keeps resolving; the docs carry a
  heads-up listing what a 0.8 host lacks and how Respondable's `:problem_details` and the gem's
  own `Permittable.error_format = :problem` interact. No code change; the gem README stays the
  canonical Permittable reference.

## 1.31.0 (2026-10-05)

The fixes from two audits, each fix put through adversarial review rounds until a reviewer
signed it off: the 2026-09-25 audit of 1.30.0 (#116–#120) and the 2026-09-30 audit of this
release's own candidate (#123–#125: values generated in `before_create`, optimistic locking
around the gem's raw writes, and time values), plus dependency refreshes (#121, #126). It is a
minor release because Sequenceable gains an option and a reader, and several fixes change
observable behaviour or raise where the gem used to silently misbehave. Read **Changed** before
upgrading: blind indexes of generated encrypted values, and of `:datetime` fields, want a
one-off backfill. No new concerns and no migrations. Every fix ships with a regression spec.
2723 examples, 0 failures (2694 on Rails 6.0), green on PostgreSQL and MySQL.

### Changed
- **Sequenceable: `reset:` periods are cut in one fixed zone**, not the per-request
  `Time.zone`. The `MAX` range and the period token both use the new `time_zone:` (default:
  `config.time_zone`, resolved at use time, else UTC). Before, two requests in different zones
  (Timezoneable, `Time.use_zone`) could issue the **same number**, and `formatted_<field>`
  without `into:` rendered a different date for readers in different zones. Apps that keep
  `Time.zone == config.time_zone` see no change. With `into:` and `reset:` (no `template:`) the
  next number also accounts for rows whose stored value already carries the period's `prefix +
  token + separator`, so a number stamped under a request zone before the upgrade is continued,
  never reissued; without `into:`, add a unique index before upgrading. (#116)
- **Sequenceable: re-declaration.** A call passing **only `assign:` and/or `time_zone:`** keeps
  the rest of the field's current config, so `sequenceable_by :sequence, assign: :manual` on a
  `Draft` subclass keeps the parent's `into:`/`prefix:`/`reset:`/`template:`. Every other
  re-declaration, a bare one included, restates the format from the defaults as before. A
  re-declaration whose full format tuple is identical to an inherited owner's now shares that
  owner's counter, instead of numbering a subclass-only series that could reissue its numbers
  (Procs compare by identity, so a draft subclass should re-declare only `assign:`).
  **Upgrading:** a subclass declared the `assign:`-only way used to number its own
  default-format series; its rows without an `into:` value now render in the parent's format,
  so backfill `into:` first. (#116)
- **Sequenceable: classes sharing a counter under `reset:` must cut the same periods.** Both
  `time_zone:` omitted, or both explicit and the same zone (compared by canonical TZInfo
  identifier, then by UTC offsets 1970–2100, so `"Kolkata"`/`"Asia/Calcutta"` match), else
  `ArgumentError` at class load. Declare `time_zone:` on the class that first declares a
  format, and declare an owner fully before its subclasses. (#116)
- **CursorPaginatable: nullable ordering columns paginate, NULLs last** in both directions on
  every adapter (PostgreSQL `NULLS LAST`, a `CASE` sort key elsewhere; the keyset WHERE uses
  the OR-expansion). NULL-ordered rows used to be silently dropped, and NULLs sorted first
  under PostgreSQL DESC and SQLite/MySQL ASC. NOT NULL columns keep the same SQL. An ordering
  column the relation did not select raises `ActiveModel::MissingAttributeError`, a stored
  non-NULL value that casts to nil raises `ArgumentError`, and ordering columns must be
  selected unaliased. (#117)
- **CursorPaginatable**: re-declaring `cursor_paginate_by` (e.g. in a subclass) changes only
  the options passed and inherits the rest, so a subclass setting only `order:` no longer
  silently disables the parent's `signed:`. (#117)
- **Paginatable**: a `DISTINCT` relation with its own `SELECT` list
  (`select(:group_id).distinct`) is counted as a subquery of the relation's own SQL, so
  `X-Total-Count` / `X-Total-Pages` count the distinct rows returned, not every underlying row.
  Only MySQL, which rejects repeated output names in a derived table (error 1060, recognised by
  driver code), retries with the select list re-aliased, and falls back to the previous
  over-count if that fails too. (#117)
- **Stateable: name collisions raise.** `stateable_by` raises `ArgumentError` when a generated
  `<state>?`/`<state>!`/`<event>!`/`may_<event>?` method or `.<state>` scope would override a
  method the class already has from ActiveRecord or another concern — an event `lock`
  overriding AR's `lock!` (which broke `with_lock` and `lock: true`), an event `restore` next
  to SoftDeletable, a state `active` next to Activatable. Use `prefix:`/`suffix:`. The reverse
  order raises too. One exemption: a state may take a scope that is still SoftDeletable's,
  Publishable's or Schedulable's untouched include-time default on the same class, so that
  concern's own macro can rename it — include that concern before `stateable_by`; only its
  affixing macro may come after. An unrenamed collision raises when the shared scope is called.
  (#120)
- **Stateable**: a re-declaration retires the methods and scopes the earlier declaration
  generated and the new one no longer lists (a subclass with `states: %i[open closed]` no
  longer answers its parent's `archive!` or `.draft`). Only methods Stateable itself defined
  are retired; a user's own method under such a name is left alone. The attribute default no
  longer forces a `:string` type onto the state column (a PG enum/citext or host-declared
  `attribute` type is kept, per declaring class), and a re-declaration without `default:` keeps
  the earlier default only while it is still a declared state. (#120)
- **Publishable**: `default_scope:` is a flag read by one lazily registered default scope,
  added only the first time a class passes `default_scope: true`, so a model that never asks
  for it keeps Rails' statement cache. An explicit `default_scope: false` on a later call or an
  STI subclass turns it off; omitting the option keeps the inherited setting. (#120)
- **Encryptable**: an encrypted field used as a friendly_id slug source raises `ArgumentError`
  — the `sluggable_by` field, a `candidates:` entry, an `alias_attribute` of the field (chains
  followed) or a bare friendly_id base — at declaration where it can, otherwise at save, before
  the row is written. The slug used to store the field's plaintext. **Upgrading:** regenerate
  those slugs from a safe field and delete the stale `friendly_id_slugs` rows (see the
  Encryptable docs). (#118)
- **SoftDeletable `cascade:` / Duplicable** now reach children hidden by Publishable's
  `default_scope: true` (drafts). Only the gem's own hiding predicates on the child's own table
  are removed; every other default-scope predicate still applies, as for Rails' `dependent:` —
  a tenant scope, a discriminator on a shared table, a joined table's same-named column. A
  `has_one` cascades to / copies the child its reader returns. Duplicable never copies a
  SoftDeletable child's soft-deleted rows into a `has_many`/`has_one` copy, whatever its
  `default_scope:` (with it off, the copy used to get them back as live rows). (#119)
- **Normalizable**: saves that skip validation (`update_attribute`, `save(validate: false)`)
  are normalized by a prepended `before_save` backstop, so Encryptable's blind index, Auditable
  and Addressable see the normalized value whatever the include order. (#120)
- **CounterCacheable**: re-declaring the same association + `count:` column replaces the
  earlier rule (it double-counted); an STI subclass can narrow an inherited counter with `if:`;
  on an STI table `recount_counter_caches!` tallies every class's rows under its own rule,
  resolving each stored type without building a record (an unknown type counts under the base
  rule instead of raising). (#120)

- **Upgrading (Encryptable + Tokenizable/Hashable/Sequenceable):** rows created before this
  release with a generated, blind-indexed encrypted value (a token, code or number) were stored
  with a **NULL** blind index. They stay unfindable by `find_by_<field>` / `where_<field>` /
  `authenticate_by_<field>` / `consume_<field>` until backfilled. `reencrypt_all!` does not
  reach them, because they are already under the current key. Run once per field:
  `Model.unscoped.where(<field>_bidx: nil).where.not(<field>: nil).find_each { |r|
  r.update_columns(<field>_bidx: Model.<field>_fingerprint(r.<field>)) }` (no callbacks, any
  key). See `docs/concerns/encryptable.md#upgrading-blind-indexes-of-generated-values`. (#123)
- **Searchable:** `searchable_by` over an `encryptable` column (or `encryptable` over a searched
  one) raises `ArgumentError` at declaration. Before, `search` ran `LIKE` against ciphertext and
  silently returned nothing. (#123)
- **Taggable:** `taggable_by` over an `encryptable` column (or `encryptable` over the tag
  column) raises `ArgumentError` at declaration. A model that includes Taggable without
  `taggable_by` and encrypts its default `:tags` is refused when `tagged_with` is called. New
  `taggable_declared` class attribute. (#123)
- **Tokenizable:** on an `encryptable :<field>, blind_index: true` token,
  `authenticate_by_<field>` / `consume_<field>` look the token up through the blind index (still
  `secure_compare`d), and `consume_<field>` clears the index along with the token. Encrypted
  without a blind index, they raise `ArgumentError` when called; before, they returned `nil` for
  every token. Generating, storing and rotating an encrypted token work as before. (#123)
- **Anonymizable:** with `lock_version`, `anonymize!` / `anonymize_all!` write their single
  UPDATE through `update_all`, bumping `lock_version` in SQL (the row's value + 1). An edit form
  loaded before the erasure now raises `StaleObjectError` instead of writing the personal data
  back. A stale anonymizing instance now erases; on Rails 7.0+ its constrained `update_columns`
  used to erase nothing while returning `true`. `update_columns`' refusals (destroyed,
  `readonly!`, `attr_readonly`) are kept. (#124)
- **Expirable:** `extend_expiry!` extends the **stored** expiry, read under a row lock, so
  concurrent extensions compound (two `+30.days` renewals give +60, not +30). An expiry assigned
  but not yet saved, and a new record, still extend from the instance's value. With optimistic
  locking, a stale instance raises `StaleObjectError` rather than losing a renewal. (#124)
- **Encryptable:** `type: :datetime` behaves like a datetime column on the same model. Under
  `time_zone_aware_attributes`, a zone-less String (a `datetime-local` form value) and a
  `datetime_select` value are wall-clock time in `Time.zone`, a `Date` is midnight there, and
  the field reads back as an `ActiveSupport::TimeWithZone`. Otherwise it follows
  `ActiveRecord.default_timezone`. It is exactly the handling Rails gives `attribute :name,
  :datetime` (ActiveRecord wraps the type in its own `TimeZoneConverter`), so `normalizes` and a
  parent's re-declaration are inherited by subclasses.
  `skip_time_zone_conversion_for_attributes` (Symbols) is honored when set before the
  `encryptable` line; on Rails 6.0–7.1 wherever it is set. From Rails 7.2, where Rails decides
  at declaration, a skip list set later or on a subclass raises `ArgumentError` when the model
  is first used, unless the field is re-declared right after it. The plaintext stays UTC
  ISO8601, so existing rows read as the same instant. A stored plaintext without `Z` or an
  offset is read in `default_timezone`, never the server's zone. (#125)
- **Encryptable:** a blind index fingerprints the field's canonical plaintext (the value cast
  through its `type:`, a `:datetime` as UTC ISO8601) on write and on lookup. `find_by_<field>` /
  `where_<field>` on a `:datetime` field find the record by any rendering of the instant,
  whatever `Time.zone` the writer, the reader or `reencrypt!` ran in, and a String finds a typed
  field (`find_by_age("042")`). `expression:` receives the cast value (a `:datetime` as a UTC
  `Time`). Lookups also try the digest the index used before, so existing rows stay findable by
  the lookup that found them. `:datetime` fields should be reindexed once (recipe in
  `docs/concerns/encryptable.md#blind-index-of-a-typed-field`, which skips rows it cannot
  decrypt); every other type's digest is unchanged. A non-numeric String on an `:integer` field
  finds nothing, as an integer column's `where`, and a value that does not cast
  (`Float::INFINITY`) is stored as `NULL` with no digest. (#125)
- **Storable:** `:datetime` keys behave like a datetime column on the same model, with the same
  `Time.zone` / `default_timezone` rules as Encryptable. The reader returns an
  `ActiveSupport::TimeWithZone` under `time_zone_aware_attributes`, `where_<key>` parses its
  argument the same way as the writer, a `datetime_select` value is wall-clock time in
  `Time.zone`, and a `default:` (a String, a `Time` or a Proc) reads back as the same value
  stored would. List the accessor in `skip_time_zone_conversion_for_attributes` to opt a key
  out. The stored UTC ISO8601 form is unchanged. (#125)
- **Publishable / SoftDeletable / Schedulable / Expirable:** `publish_at!`, `soft_delete!(at:)`,
  `start!`, `finish!`, `reschedule!`, `expire!` and `expire_all` raise `ArgumentError` before
  any hook runs when given a value that is not a time: a String must read as a date the way
  `Time.zone.parse` will read it: a four-digit year, no ordinal day, every part in range, years
  0001–9999, and only date words or a time zone (ISO 8601, RFC 2822 with its comments, HTTP
  dates, JavaScript `Date#toString`, Go and RFC 9557 forms, `"Oct 1 2026"`, `"2026-10-01 10:30
  EST"` and `"10:30 p.m."` all pass; `"junk"`, `"Monday"`, `"10:30"`, `"junk 2026"`, `"Oct 1
  26"`, `"15th of October 2026"` and `"7:30p"` do not, although `Time.zone.parse` reads them as
  June 1st, today, year 26 AD, October 1st or military zone P), and `42` or `1.hour` never cast.
  The first five used to write `NULL` and still return `true`; Expirable accepted the yearless
  words in time-zone-aware apps. Column assignment is unchanged. The check is the shared
  `Support::TimeValue.cast_argument!`. (#125)
- **SoftDeletable:** `soft_delete!(at: nil)` or a blank `at:` means now, as for `expire!`.
  `soft_delete!(at: params[:at])` with the param absent used to write `NULL`, fire the hooks and
  return `true` with nothing deleted. `publish_at!(nil)` (and blank) still writes `NULL` and
  fires the publish hooks. (#125)

### Added
- **Sequenceable**: `time_zone:` (a zone name as a String or Symbol, or an
  `ActiveSupport::TimeZone`; an unknown zone raises at class load) and
  `sequenceable_period_time(field)`, the fixed-zone period instant for `template:` lambdas that
  render a date. (#116)

### Fixed
- **Sequenceable**: re-declaring a field with `assign: :manual`, on the same class or an STI
  subclass, really stops numbering at create. Each call used to add its own `before_create`
  lambda, and the earlier `:create` one kept firing. Each field now has one symbol callback,
  registered at its first `assign: :create` declaration, honouring the receiving class's
  current declaration. (#116)
- **Paginatable**: `paginated(Model)` / `pagination_meta(Model)` with a bare model class no
  longer raises. A non-finite JSON-body `page`/`per_page` (`1e400`, NaN) falls back to the
  default instead of a 500 (Paginatable and CursorPaginatable). (#117)
- **CursorPaginatable**: boundary values are read from the stored column, so an overridden
  attribute reader no longer makes the walk repeat pages forever, and a value changed in memory
  (an `after_initialize` default) no longer keys the cursor on a value the row's sort position
  does not have. (#117)
- **Callable options**: Throttleable `by:`, WebhookVerifiable `secret:`, Deprecatable
  `notify:`, CounterCacheable `if:` and Auditable `actor:` accept every callable the macro
  validates. A lambda with no required parameter or a block is `instance_exec`'d as before; a
  lambda with a required parameter or a symbol proc is called with the controller (the record
  for `if:`/`actor:`); any other callable object gets it only when its `#call` requires an
  argument, and is otherwise called bare. These used to raise `TypeError`/`ArgumentError` (for
  `actor:`, on every save). Throttleable's `if:`/`unless:` keep their own dispatch. (#117)
- **Anonymizable**: a callable-object `with:` strategy no longer raises `NoMethodError`
  (`#arity`). (#117) A rewritten slug counts as an erased field for `clear_audit_trail:`,
  `slug: :auto` sees a slug built from an `alias_attribute` of an erased column, erasing an
  Addressable-mapped column clears its `fingerprint:` in the same UPDATE, and
  `prefix:`/`suffix:` passed on a later call are honoured (old scope names retired safely).
  (#118)
- **Idempotentable**: a replay carries the original's exact `Content-Type`, so
  `application/problem+json` is no longer replayed with `; charset=utf-8`. (#117)
- **Monetizable**: underscore-grouped amounts (`"5_5"`, `"1_000"`) are rejected (nil) like
  other mis-grouped input. (#117)
- **Filterable**: a nonzero float operand that underflows to 0.0 (`"1e-400"`) is treated as
  inexact, so `=` matches nothing and `<`/`>` compare correctly. (#117)
- **Maskable**: presets stringify non-String values before masking instead of returning them
  raw (integer SSN/phone columns were shown unmasked); integral BigDecimal/Float values render
  without `.0`. (#118)
- **Lockable**: `lock_access!` is a conditional UPDATE — a concurrent stale instance adopts the
  existing lock instead of re-minting the mailed unlock token and re-firing `after_lock`;
  `before_lock` runs after the row is claimed. `register_failed_attempt!` clears a lapsed lock
  the same way: a stale instance used to wipe a lock another request had just taken (a second
  token and `after_lock`, or, below `max_attempts`, an account left unlocked). (#118)
- **Loader**: every concern file works when required directly (`gem "concerns_on_rails",
  require: false`). The gem-level singletons live in `concerns_on_rails/core`, and a directly
  required file now also wires its sensitive fields into Rails' `filter_parameters` and
  ActiveRecord's `filter_attributes` whether required before, during (eager load,
  `config/initializers`) or after boot — unlock tokens used to be logged in clear and
  `#inspect` showed decrypted values. Deprecatable/Timezoneable require the ActiveSupport time
  extensions they use. (#118)
- **Sluggable**: a re-declaration refused by the column check no longer leaves its field
  assigned. **Duplicable**: sibling-concern detection no longer autoloads Sluggable/friendly_id
  (or raises without the loader). (#118)
- **Batch verbs** (`*_all`, `anonymize_all!`, `reencrypt_all!`, `recount_counter_caches!`, the
  cascade) on their per-record path act on exactly the rows an ordered or limited relation
  selects (`order(id: :desc).limit(2).publish_all` touched the two lowest ids), no longer raise
  under `error_on_ignored_order`, and visit each record once over a `has_many` join (hooks ran
  once per joined row); a limited joined slice instantiates one record per row. (#119)
- **Duplicable**: identity columns (token, slug, sequence number, audit trail, lock state) are
  reset on copies of children that do not include Duplicable; they used to share the original's
  token or raise `RecordNotUnique`. (#119)
- **Hooked writes** (`publish!`, a Stateable event, `soft_delete!`, `expire!`, `activate!`,
  `anonymize!`): a veto or failure restores every in-memory attribute, including a nested
  in-place edit of an already-read json value, never decrypting anything. (#119)
- **Auditable**: works on a native `json`/`jsonb` trail column (declare it without a default —
  MySQL rejects a literal JSON `DEFAULT`); earlier double-encoded trails still read, and
  `audit_trail` entries are detached from the column value. (#119)
- **Searchable**: `mode: :any` strips surrounding whitespace from the query. **Storable**:
  every non-Proc `default:` is deep-duped per read. (#120)

- **Encryptable:** a blind-indexed value that Tokenizable, Hashable or Sequenceable generates in
  `before_create` is now fingerprinted when it is generated. Before, the row was stored with a
  NULL blind index, so `find_by_<field>` never found a freshly created record. Works in either
  include or declaration order. (#123)
- **Sluggable:** a slug whose source is filled in `before_create` (Sequenceable's `into:`
  number, a Hashable code) is now built in the same `INSERT`, not left `nil` until a later save.
  friendly_id's rules still apply: an explicit slug is kept, a conflict gets the uuid suffix,
  and `candidates:` are honored. The late slug is built after every
  `before_validation`/`before_save`, so it gets what those would have done: a reserved word gets
  the uuid suffix, and the slug column's own write-mode Sanitizable and Normalizable rules are
  applied (`normalizable :slug, with: ->(v) { v.tr("-", "_") }` → `"inv_1"`). (#123)
- **Sluggable:** a slug built earlier in the same save from a source that a later
  `before_validation` then transformed (Sanitizable `on: :write`, Normalizable, your own
  callback, included after Sluggable) is rebuilt from the final value at the start of
  validation. Before, `"<b>Hello</b>"` got the slug `"b-hello-b"`. The rebuild runs before every
  validator (`reserved_words:` included) and every sibling `before_save`, and never touches an
  explicitly assigned slug. (#123)
- **Auditable:** the creation entry now includes a tracked column generated in `before_create`
  (a Sequenceable number, a Tokenizable/Hashable value, or a slug built from one), whatever the
  include order. (#123)
- **Hashable:** the report of a generated code to its siblings is a separate `before_create
  :hashable_report_generated_value`, right after the unchanged `before_create
  :assign_hashable_value`. Calling `assign_hashable_value` yourself, outside a save, only
  assigns the value. (#123)
- **Tokenizable / Hashable:** the uniqueness precheck on an encrypted field goes through the
  blind index. It used to compare against ciphertext and could never detect a collision. (#123)
- **Lockable:** with optimistic locking (`lock_version`), the raw writes —
  `register_failed_attempt!`'s increment, the `lock_access!` claim, the quiet lapsed-lock reset,
  and `unlock_by_token`'s token claim — bump `lock_version` in SQL, and the bump is now mirrored
  into the instance exactly as Rails' `increment!` does. The same instance, and the record
  `unlock_by_token` returns, save afterwards instead of raising `StaleObjectError`. On Rails
  7.0+ this also fixes `unlock_by_token` leaving the account locked: the stale instance's
  `update_columns` matched no row while the call reported success. A hook that aborts takes the
  in-memory bump back. (#124)
- **CounterCacheable:** with `lock_version` on the parent, the parent instance the child's
  association holds (`post.comments.create!`'s `post`, the one passed as `post:`, the old parent
  a foreign-key reassignment left loaded, the parent on destroy) gets the counter delta and the
  `lock_version` bump mirrored in memory — the in-memory half of native `counter_cache`'s
  `increment!`. `post.comments.create!(...); post.update!(...)` no longer raises
  `StaleObjectError`. A counter you assigned and haven't saved is left exactly as assigned,
  still pending (native `increment!` would add the delta to it), while `lock_version` is still
  bumped. When the child's save is rolled back — your `ActiveRecord::Rollback`, a later callback
  raising, a Stateable/HookedWrite hook vetoing, a rolled-back savepoint, a rolled-back
  `transaction(joinable: false)` — the mirror is taken back off the parent instance, so it stays
  saveable (native `counter_cache` leaves it stale). Only the adjustments that were actually
  rolled back are undone, and a counter or `lock_version` you assigned after the mirror is left
  as you assigned it. The undo holds the parent only weakly, once per parent and transaction, so
  long batches keep nothing in memory, and the parent stays `Marshal`-dumpable. An
  `attr_readonly` counter is not mirrored. Known limit: a parent destroyed later in the same
  rolled-back transaction keeps its mirror (reload it). Without `lock_version`, nothing changes.
  (#124)
- **Encryptable:** `reencrypt!` / `reencrypt_all!` no longer bump `lock_version`, since the
  column is pinned to itself in the rotation UPDATE. A key rotation changes no value, so records
  open in edit forms during the sweep no longer turn into `StaleObjectError`s. The ciphertext
  guard is unchanged. (#124)
- **Stateable:** `lock: true` works on records with unsaved changes (`ticket.note = "fixed";
  ticket.resolve!` saves the note with the state, as `lock: false` does); `with_lock`'s reload
  used to raise "Locking a record with unpersisted changes is not supported". For such a record
  only the state column is read (`SELECT <state> ... FOR UPDATE`) and adopted, and the guard
  decides from it (a disallowed event raises `InvalidTransition`). On a model with optimistic
  locking, a record with unsaved changes whose row has changed since it was loaded raises
  `StaleObjectError`: its changes were made against a stale copy. A deleted row raises
  `RecordNotFound`. A record without unsaved changes is still reloaded under the lock, exactly
  as before. (#124)
- **Activatable:** `toggle_active!` works on records with unsaved changes. It used `with_lock`
  too, and raised the same "unpersisted changes" error. Such a record now has only its flag read
  under the lock; it flips the row's value, and its changes save with the flip. A record without
  unsaved changes is still reloaded under the lock. (#124)
- **Encryptable:** `type: :datetime` stores a frozen or non-UTC `Time` correctly and never
  modifies it. `Time#utc` converted the caller's value in place, and a frozen `Time` was
  silently saved as `NULL`. (#125)
- **Auditable:** recording a tracked datetime no longer converts the record's (the caller's)
  `Time` to UTC in place, and a frozen `Time` no longer makes the save raise `FrozenError`.
  (#125)
- **CursorPaginatable:** minting a cursor no longer converts the page-boundary record's
  timestamp to UTC in place. (#125)
- **CursorPaginatable:** a cursor carrying a timestamp outside years 0001..9999 is an
  `InvalidCursor` (400). It used to reach the WHERE clause and raise `DatetimeFieldOverflow` on
  PostgreSQL (a 500), and SQLite compared it as text. (#125)
- **Filterable:** date/time comparison operands outside `0001-01-01`..`9999-12-31` (the portable
  SQL range) never reach the database. They are answered per operator, like out-of-range
  numbers: `?happened_at_lt=300000-01-01` is every non-NULL row, `_gt` none, and in equality /
  `in` / `not` / `not_in` such a value equals nothing. They used to raise
  `DatetimeFieldOverflow` on PostgreSQL (a 500), and SQLite answered year-10000 comparisons
  backwards. (#125)

### Internal
- New support modules: `Support::Callable`, `Support::SlugSources`,
  `Support::AssociationScope`; gem-level singletons moved to `lib/concerns_on_rails/core.rb`. A
  real-Rails-app subprocess spec covers filter wiring for direct requires.
- Dev dependencies: Rails 8.1.4, permittable 0.10.0; the permittable compatibility suite accepts
  both the pre-0.9 and 0.9+ validation messages (the gemspec still allows `~> 0.1`). (#121, #126)
- New support modules: `Support::Locking` (lock_version mirroring, row-locked reads),
  `Support::TimeValue` (verb time arguments, virtual datetimes, the portable year range),
  `Support::GeneratedValues` and `Support::EncryptedLookup` (values generated in
  `before_create`, equality lookups over encrypted columns). (#123–#125)
- Documented limits: see `docs/concerns/sequenceable.md` (zones across STI leaves under an
  abstract declarer; re-declaring an owner after its subclasses) and
  `docs/concerns/stateable.md` (a subclass stub outlives a later parent re-declaration).
  `unlock_access!`'s unconditional write is left for a follow-up. Also documented: a
  CounterCacheable parent destroyed later in the same rolled-back transaction keeps its
  in-memory mirror (reload it); Encryptable `find_by_<field>` does not apply the field's Rails
  `normalizes`; on Rails 7.2+ an Encryptable `:datetime` skip list must precede the `encryptable`
  line or be followed by a re-declaration (`docs/concerns/encryptable.md`).

## 1.30.0 (2026-09-27)

The fixes from the 2026-09-23 whole-gem audit of 1.29.0: 37 bugs (8 HIGH) across six PRs
(#109–#114). It is a minor release, not a patch, because a few fixes add an option or a method,
and several change observable behaviour. Read **Changed** before upgrading. No new
concerns and no migrations. Every fix ships with a regression spec that fails on 1.29.0.
2146 examples, 0 failures (2121 on Rails 6.0), green on PostgreSQL and MySQL.

### Changed
- **Throttleable: counters that use the default name reset once on upgrade.** The default
  rule name changes from `"rule<n>"` to `"<DeclaringController>#rule<n>"`, so the cache key
  changes, and so does the `rule` field of `rate_limited.concerns_on_rails`. Rules with an
  explicit `name:` are not affected. (#109)
- **WebhookVerifiable: rule lookup is by specificity.** A rule that names the action beats any
  catch-all, whichever class declared either. The most-derived class wins, then declaration
  order. Such actions no longer inherit a parent catch-all's `replay:`/`tolerance:`/scheme, so
  declare those on the subclass rule if you still want them. A catch-all declared before
  specific rules no longer shadows them. `commit_webhook_replay_claim` is now private. (#109)
- **Cacheable**: POST/PUT/PATCH/DELETE responses, and statuses other than
  200/203/204/206/304, no longer receive the rule's positive `Cache-Control`. `no_store` is
  unchanged. `Vary` merging is now case-insensitive, leaves `Vary: *` alone, and keeps Rails'
  own `Vary: Accept`. (#109)
- **Idempotentable: an unreachable store returns 503 `idempotency_store_unavailable`**
  (with `Retry-After`) instead of a permanent 409 `idempotency_conflict`. The action still
  does not run. Unreachable means both claims failed and both reads returned nil. (#109)
- **Filterable: numeric operands are exact, never truncated.** On an integer column,
  `?stock=5.5` now matches nothing (it used to match 5), and `?stock=1e1` matches 10 (it used
  to match 1). `?stock_lt=<huge>` returns every non-NULL row. One garbage member fails a whole
  `in`/`not_in` list closed, and garbage fails `not` closed too. A JSON `true` or boolean
  against a numeric column fails closed. `type: :integer` on a float/decimal column no longer
  truncates. A numeric `type:` on a `with:` lambda pre-casts strictly, and fails closed
  without calling the lambda. Operands over 100 characters are refused. (#113)
- **Sequenceable (STI)**: declared on an STI **base** class, all subclasses now share one
  table-wide counter. They used to each start at 1 and collide on a shared unique index.
  **Upgrade note:** a subclass that *inherited* a base declaration and numbered per type now
  jumps once to the table-wide MAX + 1. Declare `scope: :type` to keep per-type numbering, and
  index `(type, <column>)`. `next_<field>` under `scope: :type` previews the receiving class's
  sequence. (#111)
- **Hooked verbs** (Publishable, SoftDeletable, Expirable, Activatable, Anonymizable,
  Stateable): a hook's `ActiveRecord::Rollback` now vetoes the write for real. The verb
  returns `false`, and the `*_all` verbs raise `RecordNotSaved`. The exception is
  `anonymize_all!`, which skips the vetoed record and doesn't count it. After any aborted
  write, the written attributes return to their pre-call in-memory values. (#114)
- **Publishable**: with a boolean column, `Post.published.new` no longer pre-sets the flag.
  The scope is now `("published" = TRUE)`, or `<> FALSE` on Rails 6.0. (#114)
- **Expirable**: `expire!`/`expire_all` with nil or a blank time now mean "now" (they used to
  mean "never expires"). An unparseable time raises `ArgumentError`. (#114)
- **Expirable / Activatable / Schedulable**: `prefix:`/`suffix:` now also define affixed
  predicates (`term_active?`, `window_expired?`, …). The macro raises if one would shadow a
  different column's query method. (#114)
- **Auditable**: new entries store `"at"` with microseconds. Second-precision entries still
  parse. (#111)
- **Hashable**: a `:custom` alphabet with duplicate characters is de-duplicated, with a
  deprecation warning (it will raise in 2.0). Fewer than 2 distinct characters raises. (#111)

### Added
- **Idempotentable**: `on_store_unavailable:` (`:reject` default, or `:proceed` to run the
  action without deduplication). (#109)
- **Anonymizable**: `slug:` (`:auto` default, `true`, `false`). It rewrites a friendly_id slug
  built from an anonymized column to a random slug, and deletes its history rows. (#110)
- **Taggable**: `Model.normalize_tags!` rewrites rows written around the callbacks (e.g.
  `"ruby, rails"`) to the form `tagged_with` matches. It returns a count. (#112)
- **Support::UniqueRetry**: `savepoint:` runs each attempt in its own savepoint, so a retry
  works inside a caller's transaction on PostgreSQL. (#110, #111)

### Fixed
- **Encryptable**: `Model.needs_reencryption` / `reencrypt_all!` now cover the whole table.
  Rows hidden by a `default_scope` used to be skipped, and became undecryptable once the old
  key was dropped. On a relation, both cover exactly that relation. On Rails 6.0–7.0,
  `<field>_ciphertext` returns the stored ciphertext after a save, and `reencrypt!` works
  right after a save. (#110)
- **Anonymizable**: erasure is never blocked by ciphertext that won't decrypt, and one bad
  row no longer rolls back `anonymize_all!`. A slug built from erased PII is replaced in the
  same UPDATE. (#110)
- **Storable**: `where_<key>` on an `encryptable` column raises instead of silently matching
  nothing (or every row). (#110)
- **CounterCacheable**: a destroy decrements only when its DELETE removed a row, and reads
  persisted values. `belongs_to primary_key:` is honoured. A child destroyed by its parent's
  `dependent: :destroy` no longer decrements that parent, which also fixes
  `StaleObjectError`. (#111)
- **Duplicable**: counter-cache columns are zeroed on the copy, so a deep copy counts its
  children once. `duplicate!` re-reads the counters. (#111)
- **Sequenceable**: `assign_<field>!` restores the number when the save fails, so a retry
  draws a fresh one. (#111)
- **Hashable / Tokenizable**: uniqueness prechecks see sibling STI rows, and
  `regenerate_<field>!` retries work inside a caller's transaction. (#111)
- **Lockable / Addressable**: models load again when the schema is unreachable. (#111)
- **Aliasable**: `accepts_nested_attributes_for :alias` now updates and destroys existing
  children. It used to save only new ones. (#112)
- **Sanitizable**: `with: :strip, on: :write` stores plain text (`"Tom & Jerry"`, not
  `"Tom &amp; Jerry"`). It stays idempotent and linear-time, and `sanitize_all!` repairs
  double-escaped rows. (#112)
- **Addressable**: `if:`/`unless:` from later calls and subclasses are honoured. (#112)
- **Monetizable**: the writer reads the concern's own formatted output (`"$1,234.50"`).
  Garbage, NaN, Infinity and oversized input cast to nil instead of raising. (#112)
- **Normalizable**: whitespace presets treat Unicode whitespace as whitespace. (#112)
- **Maskable**: `:email`/`:phone` fail closed. A malformed value gets the full mask instead of
  being returned raw. (#112)
- **Taggable**: `taggable_by` raises on an empty `delimiter:`. (#112)
- **CursorPaginatable**: `max_per_page: 0` no longer lets a huge `per_page` overflow `LIMIT`
  (a 500). Both paginators share `Support::ScalarParam.per_page`, with a 1,000,000 ceiling. A
  cursor whose values can't be bound is a 400 `invalid_cursor`. (#113)
- **Filterable**: `1e99999999` on an unconstrained numeric column no longer costs ~1.3 s and
  476 MB per request. `contains`/`starts_with` on non-string columns match nothing, instead of
  a PostgreSQL 500. (#113)
- **Localizable / Timezoneable**: `rescue_from` handlers render under the resolved
  locale/zone. `Accept-Language` ties keep header order, and `q` is case-insensitive. (#113)
- **Stateable**: the in-memory state and `<state>_at` are restored after a vetoed transition
  or `RecordInvalid`. (#114)
- **Rails 6.0**: a hooked write aborted inside a caller's transaction no longer makes a
  record created earlier in it INSERT twice. (#114)

### Internal
- New `Support::HookedWrite` (the one before-hook → write → after-hook path) and
  `Support::NumericOperand` (Filterable's exact numeric reader). (#113, #114)
- Development dependencies: rubocop 1.91, simplecov 1.2, permittable 0.7 in the lockfile. (#106)
- CLAUDE.md describes the new behaviour. (#115)

## 1.29.0 (2026-09-21)

CI now runs **every Rails line the gemspec admits** — 6.0, 6.1, 7.0, 7.1, 7.2, 8.0 and 8.1 —
where it previously ran 7.0 through 8.0. Extending the matrix downwards found 201 failures
on the two new old lines and 0 on the new top line; all of them are fixed, and all seven
legs are green and blocking.

### Changed
- **Rails 5.x is no longer declared.** The `actionpack` / `activerecord` / `activesupport`
  floor moves from `>= 5.0` to `>= 6.0`. This drops nothing that ever worked: with
  `required_ruby_version = ">= 3.2.0"`, the `>= 5.0` half was unreachable by construction —
  Ruby 3's keyword-argument separation breaks Active Record 5.2's own `create_table`
  (`schema_statements.rb:290`), so no bundle could satisfy both. Verified rather than
  assumed: on Ruby 3.2 the suite fails 1,302 examples on Rails 5.2, every one of them
  inside the framework.

### Fixed
- **Controllers::Includable**: `?fields[table]=...` raised `LocalJumpError` ("no block
  given") on Rails 6.0. `requested_fields` called the block-less `params[:fields].each_pair`
  and chained `with_object`, but `ActionController::Parameters#each_pair` only began
  returning an Enumerator in 6.1. It now iterates with a block, which behaves the same on
  every line.
- **Models::Searchable**: the generated `search` scope raised
  `ArgumentError: wrong number of arguments (given 2, expected 1)` for every call on Rails
  6.0. Rails 6.0 forwards a scope's arguments through `define_method(name) { |*args| }`
  with no `ruby2_keywords`, so under Ruby 3 the `ranked:` keyword reaches the body as a
  trailing positional Hash. The scope now takes its options positionally and splats them
  back out — same call signature, and an unknown key still raises.

### Documented
- Two features need a line newer than the 6.0 floor, and both now say so in the README's
  compatibility table and in their own docs: `Controllers::Sortable`'s `nulls:` ordering
  (Rails 6.1+, already raised at macro time) and `Models::Aliasable`'s **query side**
  (Rails 6.1+ — resolving a `where`-hash key to an association, which is what makes Rails
  alias the join, landed in 6.1; Aliasable's read/write side works on 6.0).

### Internal
- `gemfiles/rails_6.0.gemfile`, `rails_6.1.gemfile` and `rails_8.1.gemfile`; every gemfile
  below 7.1 now pins `concurrent-ruby < 1.3.5`, which dropped its own `require "logger"`
  that Active Support only started doing for itself in 7.1.
- The spec harness clears Active Record's schema cache and (on <= 6.1)
  `ActiveSupport::Dependencies::Reference` between examples, gives anonymous spec models a
  `model_name`, and gains a `min_rails:` metadata tag for examples whose feature is version
  gated. Without the first two, specs that reuse table and model names across files saw the
  PREVIOUS file's columns and classes on 6.0/6.1.

## 1.28.9 (2026-09-19)

CI now runs the matrix the gemspec actually claims: Rails 7.0–8.0 across Ruby 3.2/3.3/3.4,
plus **PostgreSQL and MySQL** alongside SQLite. The suite had only ever run on SQLite, which
is the most permissive of the three, and the first green-on-SQLite run of the new matrix
failed 29 examples on MySQL and 7 on PostgreSQL.

Almost all of those were specs asserting SQLite's own SQL rather than the gem misbehaving —
but one was a real bug, and it is the reason this is a release and not just a CI change.

### Fixed
- **Models::Taggable**: `tagged_with` was broken on MySQL and inconsistent on PostgreSQL.
  - On **MySQL** every `tagged_with` query was a **syntax error**. The clause inlined
    `ESCAPE '\'` into hand-written SQL, and MySQL treats backslash as an escape character
    inside string literals, so the escape consumed its own closing quote. SQLite and
    PostgreSQL (with `standard_conforming_strings`) read it as a literal backslash, which is
    why this was invisible for so long. The clause is now built with Arel `matches`, so the
    adapter quotes the escape character itself — one code path, no per-adapter branching.
  - On **PostgreSQL** `tagged_with` was case-SENSITIVE, while on SQLite and MySQL it folded
    case: the same query returned different rows depending on the database. It is now
    case-insensitive on all three (`ILIKE` on PostgreSQL).

  ⚠️ **PostgreSQL users: this widens `tagged_with`.** A lookup that was case-sensitive before
  now also matches differently-cased tags. That is the documented intent of the concern and
  it makes the three adapters agree, but it is a behaviour change on upgrade. If you relied
  on case-sensitive matching, declare `taggable_by :tags, downcase: true` and fold on write.
  SQLite and MySQL users see no change. Note the Ruby-side helpers (`tagged_with?`,
  `all_tags`, `tag_counts`) still compare exactly — `downcase: true` is what makes the scope
  and the helpers agree.

### Internal
- **CI**: `.github/workflows/ci.yml` gains a Rails-version axis (7.0, 7.1, 7.2, 8.0 × Ruby
  3.2/3.3/3.4, via `gemfiles/*.gemfile`) and an adapter axis (PostgreSQL and MySQL service
  containers). `DB=postgresql` / `DB=mysql2` selects the adapter locally; SQLite stays the
  default so a plain checkout still needs no services. (#102)
- **Specs**: examples that asserted SQL now build the expected fragment from the
  connection's own quoting, via new `TestDatabase.quoted_table` / `quoted_column` /
  `qualified` helpers and `sqlite?` / `postgresql?` / `mysql?` predicates — so an assertion
  means the same thing on every adapter instead of encoding SQLite's. Several examples got
  *stronger* in the process: the Sortable NULL-ordering pair now asserts the PostgreSQL
  native-`NULLS` branch and the portable-`CASE` branch separately, each also asserting the
  other is absent.
- Three examples depended on SQLite-only tolerance rather than on the gem: a grouped
  relation selecting `*` (rejected by PostgreSQL, and by MySQL under `only_full_group_by`),
  a non-finite Float written to a float column (SQLite's adapter overrides `quote` for
  those; MySQL emits a bare `NaN`), and a NULL page-boundary fixture that assumed SQLite's
  NULLs-first ordering (PostgreSQL sorts NULLs last ascending).

### Known gap
- `Models::Storable` guards its JSON extraction with `json_valid` on SQLite only. MySQL has
  `JSON_VALID()` (5.7.8+) and could have the same guard; it was left alone deliberately
  rather than shipped unverified, since a wrong guess there would break every
  `where_<key>` query on that adapter. PostgreSQL has no equivalent before PG 16's
  `IS JSON`. Now that the MySQL leg runs, this is a small follow-up.

## 1.28.8 (2026-09-19)

The last six open feature PRs, released as a patch by request. These had never been
reviewed — they were excluded from the previous two waves because they would not merge —
so each was rebased onto master, reviewed adversarially, and fixed. **Five of the six
carried a CRITICAL defect**, two of which could destroy data. The `### Fixed` section is
the important one; several entries describe behaviour that never worked as documented.

Also fixes a live defect in `Support::ErrorEnvelope` found during the review, which
affected eight concerns on 1.28.7 and earlier. 1828 examples, 0 failures.

### Added
- **Models::Encryptable**: key rotation. `ConcernsOnRails.configure_encryption { |c|
  c.key_id = 1; c.previous_keys = { 0 => old } }` — new writes stamp `key_id`, reads
  decrypt with whichever configured key the envelope names (unknown id → `DecryptionError`
  naming it), and blind-index lookups match current + previous digests.
  `Model.needs_reencryption(*fields)`, `Model.reencrypt_all!(*fields)` /
  `record.reencrypt!`, and `<field>_key_id`. Per-field `key:` fields sit outside rotation.
  The envelope format is unchanged: 1.28.x already wrote and authenticated a `key_id` byte,
  so every existing row is a key-id-0 envelope and decrypts untouched after upgrading. (#77)
- **Models::Lockable**: `lockable_by … unlock_token:` mints a URL-safe token in the same
  write as the lock, for self-service unlock links without Devise.
  `User.unlock_by_token(token)` consumes it once — constant-time compare, one conditional
  UPDATE decides the winner, hooks fire — and the token lives exactly as long as the lock.
  Cleared on every unlock path, reset by Duplicable, and registered with the
  filter_parameters registry. (#61)
- **Models::Stateable**: `stateable_by … timestamps: true` (or a list of states) stamps
  `<state>_at` in the same write as the state change, for guarded events, direct setters,
  `transition_to!` and `transition_all`. Per-event `before_<event>` / `after_<event>` hooks
  fire inside the generic `before_transition` / `after_transition` pair and the same
  transaction, and may be declared `private`. (#49)
- **Controllers::Filterable**: `filter_by … operators: true` (or a subset) adds `not`,
  `gt`, `gte`, `lt`, `lte`, `in`, `not_in`, `null`, `contains` and `starts_with` to
  direct-where filters, read as a suffix (`?price_gte=10`) or in bracket form
  (`?price[gte]=10`). Every operator comes from a frozen allow-list mapped to a fixed Arel
  node, so no param string reaches SQL. Values are cast through the column's type or the
  new `type:` option, which also pre-casts what a `with:` lambda receives. Opt-in per
  filter; existing filters are unchanged. (#46)
- **Controllers::WebhookVerifiable**: `verify_webhook … replay:` / `replay_ttl:` rejects a
  redelivery with 409 `webhook_replayed` — replay protection for the schemes that carry no
  timestamp (GitHub, Shopify, plain HMAC). The check runs only after the signature
  verifies. A short claim is taken before the action and promoted on completion, and
  released on a 5xx so a transient failure does not burn the delivery id. (#60)
- **Controllers::Respondable**: `render_success` accepts `location:` and `headers:`, and
  gains `render_created(data:, location:)` (201 + `Location`) and `render_invalid(record)`
  (422 + the record's `full_messages`). Header names and values are stripped of bytes a
  header line cannot carry, and a `Link` value is appended to an existing one — matched
  case-insensitively — rather than replacing it. Works in both the envelope and the
  problem-details format. (#105, replacing #74)

### Changed
- **Controllers::Filterable**: an uncastable comparison value (`?price_gte=abc`) returns
  `none` rather than matching. Fail-closed was chosen because ignoring the filter would
  return the very rows the client tried to exclude; it matches what plain `where` already
  does with the same input, and is scoped to the four new comparison operators so no
  pre-existing filter changes on upgrade. `contains` / `starts_with` are case-INsensitive
  on every adapter — there is no `case_sensitive:` option. (#46)
- **Models::Stateable**: `timestamps:` refuses to derive a stamp column from a state named
  `created` or `updated`, which would otherwise target Rails' own `created_at`/`updated_at`.
  Stamp columns are NOT affixed by `prefix:`/`suffix:`, so a state named `published` or
  `deleted` collides with Publishable's and SoftDeletable's columns — rename the state or
  leave it out of `timestamps:`. (#49)
- **Models::Encryptable**: `record.reencrypt!` rewrites through a guarded `UPDATE` that
  matches the ciphertext read at load, then reloads. A row written by someone else in the
  meantime is left alone instead of being reverted, and a field with unsaved changes is
  skipped rather than silently committed. (#77)

### Fixed
- **Support::ErrorEnvelope**: the `errors:` keyword was passed to a host app's
  `render_error` whenever details were present, but several concerns document the override
  contract as `render_error(message:, status:, code:)`. Such an app got `ArgumentError:
  unknown keyword: :errors` at request time — a 500 instead of the 4xx, on exactly the path
  that has something to report. The previous guard tested `details` alone, so it covered
  only the empty case, i.e. the one that was never broken. This reached every concern that
  funnels through the envelope, most commonly ErrorHandleable's rescued `RecordInvalid`.
- **Models::Encryptable**: `previous_keys=` printed the offending hash's keys on a bad
  shape, so an inverted `{ ENV["KEY_V1"] => 0 }` raised **with the live key in the exception
  message** — into logs, backtraces and error trackers. Only the value's class is reported
  now. (#77)
- **Models::Encryptable**: `needs_reencryption` detected MySQL by adapter name, so Trilogy
  (Rails 7.1+) and MariaDB fell through to a case-folding comparison and returned **zero
  rows**. `reencrypt_all!` then reported 0, an operator would conclude the rotation was
  complete and drop the old key, and every pre-rotation row would become permanently
  undecryptable. (#77)
- **Models::Lockable**: a `before_unlock` / `after_unlock` hook that vetoed the unlock
  permanently burned the token while leaving the account locked — the claim ran in a bare
  transaction that joined the enclosing one, so `unlock_access!`'s savepoint rolled back
  while the claim committed. The user's emailed link was dead with no way back. The claim
  now takes its own savepoint and is rolled back with the unlock. (#61)
- **Models::Lockable**: `unlock_by_token` no longer honours a token once the lock has
  lapsed, and no longer uses `unscoped` — a mailed link could otherwise reach a row hidden
  behind a `default_scope` (a soft-deleted or deactivated account). (#61)
- **Controllers::WebhookVerifiable**: a store answering `#write` but not `#read` passed
  declaration-time validation and then provided **no replay protection at all**, silently —
  the endpoint looked protected and accepted every redelivery. Both methods are now
  required. (#60)
- **Controllers::WebhookVerifiable**: the Stripe replay key hashed the raw
  `Stripe-Signature` header, which is *parsed* rather than compared — appending an unknown
  `v0=…` pair or re-spacing the commas produced a still-valid header with a fresh key,
  defeating the protection. Stripe now keys off the signed `"<timestamp>.<body>"` payload.
  (#60)
- **Controllers::WebhookVerifiable**: `replay: false` raised at class load, so
  `replay: Rails.env.production?` broke controller loading in development and test. It is
  now a synonym for "off". (#60)
- **Controllers::Respondable**: caller-supplied header **names** reached the response
  unsanitized, so a CR/LF in an interpolated name was response splitting. Names now go
  through the same filter as values, widened from CR/LF to the full illegal-byte range.
  (#105)
- **Controllers::Filterable**: a bracket-form operator with a blank value
  (`?price[gte]=`) became `price > NULL` and returned **nothing**, while the documented
  equivalent `?price_gte=` correctly returned everything — an empty min/max box silently
  emptied the result set. Both forms now skip blanks, and both honour a boolean `false`.
  (#46)
- **Controllers::Filterable**: `?stock_gt=twelve` silently became `stock > 0` and returned
  the stocked rows (`ActiveModel::Type::Integer#cast("twelve")` is `0`, not `nil`), while
  the same typo on a datetime column returned none — one malformed request answered two
  opposite ways. (#46)
- **Controllers::Filterable**: LIKE escaping no longer relies on `sanitize_sql_like`, which
  is not public before Rails 5.1 while the gemspec claims `>= 5.0`. (#46)

### Internal
- Docs corrected: "Never `update_column(s)` an encrypted field — those bypass the type and
  write raw plaintext" was **false** (`update_columns` serializes through the attribute
  type), and `reencrypt_all!` is built on it. (#77)

## 1.28.7 (2026-09-19)

The eight PRs held back from 1.28.6, released as a patch by request. Each carried a
CRITICAL or a design-level defect found in review; each now carries the fix, and in
most cases a spec that was verified to fail against the unfixed code. Read the
`### Fixed` section: several of these defects were live in the PRs' own green CI,
and two of them are security-shaped.

Also in this release: the Rails 8.1 component bumps are unblocked, and `json` is
pinned below 3 (json 3 removes `JSON.generate(..., quirks_mode:)`, which
ActiveSupport 7.1 calls, and changes `JSON.parse`'s positional options, which
ActiveSupport 8.1 uses — with json 3.0.2 the suite fails in Storable's decode path).
1730 examples, 0 failures.

### Added
- **Controllers::Cacheable**: `etag_with` folds request context into the ETag —
  presets `:locale` / `:format` / `:query`, controller-method Symbols, or a block — so
  locale-, fieldset- or role-dependent representations of one resource never share a
  validator; each source adds its implied `Vary` (`vary:` overrides, `vary: false`
  suppresses), merged with the `http_cache_actions` policy. `stale_resource?` /
  `set_cache_validators` gain a per-call `extras:`. (#48)
- **Controllers::Authorizable**: denials instrument
  `authorization_denied.concerns_on_rails` (controller, action, actor_id, actor_type,
  rule name, status, message) via the `on_authorization_denied(rule)` override point;
  `authorize_by`/`require_role` accept `name:`. `skip_authorization only:/except:`
  exempts actions from every rule, inherited ones included. `authorized?(action)`
  evaluates the rules without rendering, for view predicates. (#68)
- **Controllers::Timezoneable**: `persist:` writes a param-chosen zone into the
  `cookie:` cookie; `response_header:` emits the resolved zone (`X-Time-Zone` or a
  custom name) and appends `Vary: Time-Zone`; `time_zone_source` reports which source
  won. (#71)
- **Controllers::Sortable**: `params[:sort]` accepts JSON:API-style `-key` / `+key`
  per-column direction prefixes, and `sortable_by` accepts rule hashes —
  `key: { column: "table.column", joins:, join: :left|:inner, nulls: :first|:last }` —
  for association-column sorting (lazy LEFT OUTER JOIN by default) and NULLs pinned
  first or last (Rails 6.1+). (#63)
- **Models::Searchable**: `searchable_by ..., ranked: true` orders `search` results by
  relevance — exact, then prefix, then substring, earlier-declared columns first
  within a tier — via a portable CASE expression; the relation's existing ORDER BY
  becomes the tiebreaker. `search(q, ranked:)` overrides per call and `search_rank(q)`
  exposes the score expression. (#64)
- **Models::Normalizable**: `with:` accepts an Array of presets/callables applied left
  to right, validated at class load. New presets `:strip`, `:capitalize`, `:titleize`,
  `:parameterize`, `:nullify_blank` and `:url`. `Model.normalize(field, value)` applies
  a field's rule to a bare value for lookups and params. (#66)
- **Models::Sanitizable**: `sanitized_attributes` and a `sanitized:` serialization
  option — `as_json(sanitized: true | [:fields])` — which composes with
  `only:`/`except:`, is carried into `include:` children, and sanitizes the *serialized*
  value so a Maskable mask survives. `Model.sanitize_all!(*fields)` rewrites legacy rows
  in place for the current scope (by default the `on: :write` fields only), transactional
  via `Support::BatchOps`, refreshing Encryptable blind indexes. (#72)
- **Models::Storable**: `where_<accessor>(value)` scope per key — equality on a stored
  key via `json_extract` (SQLite), `->>` (PostgreSQL) or `JSON_UNQUOTE(JSON_EXTRACT())`
  (MySQL). Values are cast as the writer stores them; `where_<key>(nil)` matches
  unset/null. Opt out per key or per macro with `query: false`. (#76)
- **Support::VaryHeader**: shared `Vary` appender used by Timezoneable and Localizable —
  seeds Rails' own `Accept` dimension, appends rather than clobbers, de-duplicates
  case-insensitively and leaves `Vary: *` alone. (#71)

### Changed
- **Controllers::Cacheable**: a response whose ETag varies on a dimension `Vary` cannot
  express — a block or controller-method source, or any source with `vary: false` — is
  now emitted as `Cache-Control: private` regardless of the rule's declared
  `visibility:`. Such a response is not shareable, and there is no `Vary` that makes it
  so. (#48)
- **Controllers::Sortable**: PostgreSQL uses native `NULLS FIRST/LAST`; every other
  adapter gets the portable `CASE WHEN col IS NULL` equivalent. A `default:` outside the
  allow-list orders the relation without becoming client-selectable, repeated sort keys
  collapse to their first occurrence, and `+` must be percent-encoded as `%2B` (Rack
  decodes a raw `+` to a space). `sort_requests` is the override point; `sort_fields` is
  read-only. (#63)
- **Controllers::Authorizable**: the denial payload carries `actor_id:`/`actor_type:`
  rather than the `current_user` object — notification payloads are not filtered by
  `config.filter_parameters`. (#68)
- **Models::Normalizable**: `:url` accepts only `http`/`https`; a value carrying any
  other scheme is returned stripped rather than blessed as normalized. `:titleize` is
  deliberately **not** `String#titleize`. (#66)
- **Models::Storable**: a `where_<key>` scope whose name is already taken no longer
  aborts the declaration — it is skipped with a deprecator warning, so an existing model
  defining that method still boots after an upgrade. (#76)
- **Models::Searchable**: a grouped relation is returned unranked, since a rank
  `ORDER BY` over `GROUP BY` is an error on PostgreSQL and on MySQL under
  `ONLY_FULL_GROUP_BY`. (#64)

### Fixed
- **Controllers::Authorizable**: `skip_authorization except: []` (or `false`, or `""`)
  exempted **every** action of the controller and all its subclasses — each of those
  values is truthy while matching no real action name, so the `!except.include?(action)`
  test was true everywhere. `except: Rails.env.production? && :destroy` is the realistic
  spelling. Now rejected at class load, along with non-Symbol/String entries; `only:`
  still accepts them, where they are inert. (#68)
- **Models::Sanitizable**: `serializable_hash` re-read the raw column instead of
  post-processing the serialized value, so on a model including both Maskable and
  Sanitizable it overwrote the mask with sanitized plaintext — order-dependently, and
  therefore silently. (#72)
- **Controllers::Timezoneable**: the `cookie:` source now works on a real
  `ActionController::Base`. `#cookies` is PRIVATE there, so the `respond_to?(:cookies)`
  guard was always false and the documented cookie source silently did nothing in every
  real Rails app; only the specs' public-`cookies` double made it look alive. Both guards
  now ask `respond_to?(:cookies, true)`. (#71)
- **Controllers::Timezoneable**: `Vary` is no longer written before the action runs,
  which suppressed Rails' own `Vary: Accept` (`_set_vary_header` only adds it when `Vary`
  is blank) and let a shared cache serve a JSON body to an HTML request. (#71)
- **Controllers::Sortable**: MySQL is detected by behaviour rather than by adapter name.
  The previous `adapter_name.include?("mysql")` test was false for Trilogy, so a
  `nulls:` rule emitted PostgreSQL syntax against MySQL 8 — a 1064 parse error on every
  request using that sort key. A dotted Symbol column (`sortable_by :"authors.name"`)
  is quoted correctly again; it had regressed to `"posts"."authors.name"`. Sort keys are
  de-duplicated, so `?sort=` with thousands of repeated keys no longer builds thousands
  of ORDER BY terms. (#63)
- **Models::Normalizable**: `:titleize` no longer destroys data. It was
  `Inflector.titleize`, i.e. `humanize(underscore(v))`, which deleted characters —
  `"Jean-Luc Picard"` → `"Jean Luc Picard"`, `"customer_id"` → `"Customer"` — and ran in
  `before_validation`, so the original was gone. `:url` no longer drops a URL's
  `userinfo` on Ruby's newer `uri` versions. (#66)
- **Models::Storable**: `serialize :settings, coder: JSON, type: Hash` — the form Rails
  7.1's own deprecation message directs users to — was misclassified as a non-JSON coder,
  so the whole query feature refused to run on a perfectly queryable column. A blank or
  corrupt store value no longer makes every `where_` query raise on SQLite. A read-only
  finder no longer mutates the caller's `Time`. Key names are validated at macro time.
  (#76)
- **Models::CounterCacheable**: the locking spec added in 1.28.6 matched the SQLite
  transaction statement with `start_with?("begin")`; Rails 7.2+ switched SQLite to
  IMMEDIATE transactions and upcased it, so the assertion silently found nothing on
  Rails 8.x. Test-only.

### Internal
- `json` is pinned to `< 3` in the Gemfile. Verified against a real 8.1.3.1 gemset:
  with json 3.0.2 the suite fails in Storable's decode path; with `json < 3` Rails
  8.1.3.1 is green.
- `require "active_support/notifications"` added to `authorizable.rb` and
  `error_handleable.rb`, which instrument without requiring it — a direct require of
  either file used to `NameError` on the first event. (#68)

## 1.28.6 (2026-09-18)

Ten feature PRs deepening existing concerns, released as a patch by request: no new
concerns and no dependency changes, though several add an optional column or option.
Every PR was reviewed before merge and carries the review's fixes; the `### Changed`
and `### Fixed` sections below are those fixes, and they are the ones to read — a few
tighten validation or start raising where the code used to accept bad input silently.
Eight further PRs were reviewed in the same pass and held back: they carry defects
that need more than a patch-sized change.

### Added
- **Models::Maskable**: `masked_attributes` (every declared field masked, keyed like
  `attributes`) and a `masked:` serialization option — `as_json(masked: true)` /
  `to_json(masked: true)` / `serializable_hash(masked: true)` swap the declared fields
  for their masked forms (`masked: [:email]` for a subset; undeclared fields raise).
  Composes with `only:`/`except:`/`methods:`/`include:`; plain serialization is
  unchanged. (#65)
- **Models::Activatable**: `before_activate` / `after_activate` / `before_deactivate` /
  `after_deactivate` hooks (one transaction with the write; a raising after-hook rolls
  back, a failed update skips it; overriding one moves that direction's batch verb to
  the per-record path) and `activatable_by timestamps:` (`true` → `activated_at` /
  `deactivated_at` stamped on each transition, or a Hash to rename/drop a side). The
  batch fast path stamps too. (#78)
- **Models::Hashable**: `prefix:` prepends a literal to generated values (Stripe-style
  public IDs such as `ord_k7m3pq9a`; string types only), and `to_param: true` makes the
  hashed field the URL parameter (falls back to the id while blank). Both validated at
  class load. (#70)
- **Models::Tokenizable**: `tokenizable_by … expires_in:` gives a token a lifetime —
  `<field>_expires_at` is stamped on every generation, `authenticate_by_<field>` refuses
  an expired token, `<field>_expired?` and the `<field>_expired` scope report it. New
  `consume_<field>(value)` (every field) authenticates and revokes in one race-safe step
  for single-use tokens. (#51)
- **Models::Auditable**: `ConcernsOnRails.setup { |c| c.audit_actor = -> { Current.user&.id } }`
  sets the `"by"` actor once for every audited model that passes no `actor:` (resolved
  per save, `instance_exec`'d on the record); `actor: false` opts a model out, and
  `actor: :method_name` stamps a record method's value. (#50)
- **Models::CounterCacheable**: `recount_counter_caches!(association, parents:)` repairs
  only the given parents (ids, records or a relation) — locked, zeroed and re-tallied in
  one transaction, other rows untouched — so a post-import fix is O(their children).
  Empty `parents:` is a no-op; the association is required when more than one is
  declared. (#75)
- **Controllers::Includable**: nested include allow-lists — `includable :author,
  comments: :author` accepts `?include=comments.author` (a path must match every
  segment). `requested_includes(as: :query | :paths | :json)` returns the sanitized
  includes for `includes`/`preload`, JSON:API serializers, or `as_json(include:)`;
  `requested_include_paths` exposes the dotted paths. `default:` loads named paths when
  `?include` is absent (blank opts out); `strategy:` picks
  `includes`/`preload`/`eager_load`. New `Support::IncludeTree`. (#69)
- **Controllers::Idempotentable**: replays now carry the original response's `Location`,
  `Content-Location`, `ETag`, `Last-Modified` and `Link` headers, so a retried `create`
  still says where the resource lives. `idempotent_actions … headers:` tunes the
  allow-list (`[]` to capture none). Records written before this release replay
  unchanged. (#47)
- **Controllers::Throttleable**: `throttle_by … if:/unless:` per-request skip conditions
  (Symbol method or callable; both must pass), mirroring Rails 7.2's `rate_limit`. A
  throttled request instruments `rate_limited.concerns_on_rails` (rule, discriminator,
  count/limit/period, reset_at/retry_after, controller, action) through the new public
  `on_rate_limited(rule, result)` hook. (#44)
- **Controllers::Respondable**: `respondable_by error_format: :problem_details,
  problem_type_base:` makes `render_error` emit RFC 9457 `application/problem+json`
  documents (`type`, `title`, `status`, `detail`, `instance`, plus `code`/`errors`
  extensions). Every concern that renders errors through Respondable follows, so the
  switch is app-wide. The default stays `:envelope`. (#57)

### Changed
- **Controllers::Throttleable**: with several applicable rules the `X-RateLimit-*`
  headers now describe the tightest passing rule (fewest remaining) instead of the last
  one declared, and a tie on remaining is broken by the rule that resets *last* — so the
  advertised `X-RateLimit-Reset` can no longer promise a 60-second wait when an hourly
  rule is the real budget. `result[:discriminator]` is now available to
  `throttled_response`. Note it is raw personal data (an IP or a user id) in the
  instrumentation payload too; override `on_rate_limited` to hash or drop it. (#44)
- **Controllers::Throttleable**: `if:`/`unless:` conditions are now arity-aware — a
  one-argument callable receives the controller, a zero-arity Proc is still
  `instance_exec`'d. Previously a `->(c) { … }` condition raised `ArgumentError` on
  every request. (#44)
- **Models::Auditable**: an explicit `actor: nil` now keeps meaning "never record who"
  and no longer falls through to the gem-wide `config.audit_actor`; only omitting
  `actor:` takes the fallback. `config.audit_actor` accepts a non-Proc callable and
  `false` (a synonym for nil), and rejects a lambda that demands arguments at
  configuration time rather than raising inside `before_save`. (#50)
- **Models::CounterCacheable**: `recount_counter_caches!` now raises `ArgumentError`
  for an association with no declared counter, instead of returning `{}` as a silent
  success; and a scoped repair locks the named parent rows before tallying, so a
  concurrent child write can no longer be lost. (#75)
- **Controllers::Idempotentable**: response-header capture is case-insensitive, so an
  app that sets `location` rather than `Location` (correct under Rack 3) is captured on
  every supported Rails version, not only 7.1+. `idempotency_scope` is now a documented
  public override point — the default namespace has no per-principal component, so two
  users sharing a client-chosen key can be served each other's cached response. (#47)
- **Controllers::Respondable**: the problem-details media type is emitted as bare
  `application/problem+json`, with no `charset` parameter — RFC 9457 registers none, and
  strict clients reject the parameterised form. (#57)

### Fixed
- **Models::Activatable**: lifecycle hooks are invoked with `send`, so a `private` hook
  override runs instead of raising `NoMethodError` — which in a batch verb aborted and
  rolled back the whole run. (#78)
- **Models::Hashable**: the `to_param: true` / Sluggable conflict now raises in *either*
  declaration order. With Hashable declared first, friendly_id's `to_param` used to land
  above Hashable's and silently win, so `to_param: true` did nothing. (#70)
- **Models::Tokenizable**: `expires_in:` now requires an `ActiveSupport::Duration` or a
  `Numeric`. `expires_in: 2.hours.from_now` was accepted as ~1.8 billion seconds (tokens
  effectively never expired) and `expires_in: "2 hours"` as 2 seconds. A model missing
  both token columns now reports them in one error. (#51)
- **Controllers::Includable**: `requested_includes(as: :paths)` returns a fresh array on
  the `default:` path; it previously handed back the class attribute itself, so a caller
  mutating the result corrupted every later request in the process. (#69)

## 1.28.5 (2026-09-17)

Eight feature PRs deepening existing concerns, released as a patch by request:
no new concerns and no dependency changes, though several add an optional
column or option. Every PR was reviewed before merge and carries the review's
fixes; the notes below call out the ones that change a documented behaviour.
1522 examples, 0 failures.

### Added
- **Models::Schedulable**: `overlapping(from, to)` scope and `overlaps?`
  predicate for booking-clash checks. Open-ended windows (a `NULL` start or
  end), touching intervals, reversed arguments and Range forms behave
  identically in SQL and in Ruby. Affixable like the other scopes. (#58)
- **Models::Duplicable**: per-call `only:` / `except:` association selection —
  `invoice.duplicate!(except: :line_items)`. The macro's list stays the
  ceiling, so a controller param cannot smuggle in an undeclared association.
  An explicit `nil` counts as passed, not absent, so an empty checkbox list
  copies nothing rather than everything. (#73)
- **Models::Monetizable**: scope-aware `sum_`, `average_`, `minimum_` and
  `maximum_<name>` aggregates plus their `formatted_` twins, with per-call
  formatting overrides. BigDecimal throughout; a grouped relation returns a
  Hash of converted values instead of raising. (#67)
- **Models::Taggable**: `tag_counts` — tag to record count in one `GROUP BY`
  query, relation-aware, with `limit:` for the top N. A `select`, `group` or
  `order` on the relation is stripped; a `limit`/`offset` window is honoured by
  resolving it to ids first. (#56)
- **Models::Expirable**: `before_expire` / `after_expire` lifecycle hooks,
  `expire_in!(duration)` and `clear_expiry!`. The hooks fire when a write
  actually expires the record; a future time only schedules expiry and fires
  nothing, so `after_expire { account.downgrade! }` is safe next to
  `trial.expire_in!(14.days)`. Overriding either hook moves `expire_all` to the
  per-record path. (#54)
- **Controllers::SecureHeadable**: HSTS, cross-origin (COOP/COEP/CORP) and
  Permissions-Policy presets, plus the `:recommended` and
  `:cross_origin_isolation` bundles. `:recommended` uses `(self)`-scoped
  permission values, so it denies third-party frames without disabling the
  app's own camera, microphone, geolocation or Payment Request. HSTS is skipped
  on a plaintext request (RFC 6797 §7.2) and never overwrites a stricter value
  already on the response. (#55)
- **Models::Addressable**: `address_fingerprint` (SHA-256 of the normalized
  address), `same_address_as?`, `address_parts_changed?` and a `fingerprint:`
  column option with a `with_address` finder for deduplication reports. The
  column is stamped in `before_save`, after every `before_validation`, so a
  sibling concern rewriting a mapped column cannot desync it. (#79)
- **Controllers::Localizable**: `Content-Language` response header and
  `Vary: Accept-Language`, both written before the action so a
  `rescue_from`-rendered error carries them. Rails' own `Vary: Accept` is
  preserved rather than suppressed, and `Vary` is advertised only when
  `Accept-Language` can actually change the resolved locale. (#53)

### Notes
- **Addressable** defines `address_changed?` only when the model has no
  `address` column of its own, so it never shadows ActiveModel's dirty
  predicate; `address_parts_changed?` is always available.
- Existing rows keep a `NULL` address fingerprint until they are re-saved.
  Backfill with `Model.find_each(&:save)`; `update_columns`, `insert_all` and
  `upsert_all` bypass callbacks and leave it stale.
- The address digest is unkeyed, so treat the column as revealing the address.
  Do not pair it with an `encryptable` address column.

## 1.28.4 (2026-09-16)

Eleven bug-fix PRs (#91–#101) from the audit of the shipped gem, released as a
patch: no new concerns, no new options, no migrations, no dependency changes.
Two close fail-open holes (WebhookVerifiable, Encryptable); the rest are
correctness fixes for behaviour the docs already promised. Every fix ships with
a regression spec that fails on 1.28.3. 1460 examples, 0 failures.

### Security
- **Controllers::WebhookVerifiable**: verification could be skipped entirely,
  leaving the action to run on an unverified — possibly forged — payload. Two
  paths: `webhook_verification_failed` returned `nil` when there was no response
  object to render into, which left the `before_action` chain unhalted; and
  `webhook_rule_for_action` returned `nil` (read as "no rule applies, carry on")
  when `action_name` was unresolvable or `""`. Both fail closed now — the first
  raises, the second falls back to the catch-all rule, or to a lone declared
  rule, and verifies. With several action-specific rules and no catch-all it
  raises rather than verifying against an arbitrary provider's secret, which
  would reject a valid delivery as "signature invalid". The render guard also
  honours a `render_error` override on its own, so a controller supplying one
  but no response object renders its rejection instead of raising. Mirrors the
  fix Authorizable got in 1.22. A resolvable action simply not covered by any
  rule still passes through untouched. (#92)
- **Models::Encryptable**: `<field>_ciphertext` — documented for "asserting no
  plaintext is at rest" — returned the caller's **plaintext** whenever the value
  had not round-tripped through the database (a new record, or any pending
  assignment: exactly the state inside a `before_save`, a validator, or an
  error-reporting path), so `log.info(user.ssn_ciphertext)` wrote the SSN
  straight to the log. It returns `nil` in that state now. `<field>_encrypted?`
  used a bare `.present?`, true for plaintext too; it now checks that what is
  stored really is an encryption envelope, via the new
  `Support::Encryptor.envelope?`. (#97)

### Fixed
- **Models::Aliasable**: an aliased `belongs_to` carrying `counter_cache:`
  double-counted. The alias copy kept the `:counter_cache` option, and because
  the `#association` override maps the alias back to the same association
  object, ActiveRecord's counter-cache pass fired once per name — the parent's
  count came out doubled on create and doubled on destroy, drifting permanently
  negative once rows predating the alias were removed. The copy no longer
  carries the option; the source reflection still owns the counter. (#93)
- **Controllers::Paginatable**: `?page=99999999999999999999` was an
  unauthenticated 500 — `(page - 1) * per_page` produced an offset no backend
  accepts (`StatementInvalid` on a relation, `RangeError` on an Array). `page`
  is now clamped to `MAX_PAGE` (1,000,000) and comes back as an empty page past
  the end; `per_page` is held under the matching `MAX_PER_PAGE`, since with
  `max_per_page: 0` ("no cap") the identical value overflowed `LIMIT` instead.
  `paginate_by` also validates `per_page` now: 0 and negatives raise
  `ArgumentError` at class-load time instead of misbehaving on every request
  (`per_page: -1` means `LIMIT -1`, i.e. NO LIMIT on SQLite and MySQL —
  serialising the whole table; `per_page: 0` made every page permanently empty).
  A negative `max_per_page` still means "no cap", as documented. (#94)
- **Models::Taggable**: `all_tags` raised on PostgreSQL for any model that also
  includes `Models::Sortable` — `SELECT DISTINCT` cannot be ordered by a column
  outside the select list, and Sortable installs exactly such a `default_scope`.
  The inherited `ORDER BY` is dropped with `reorder(nil)`; the result is sorted
  in Ruby anyway. Passed on SQLite, which permits it. (#95)
- **Models::Lockable, Models::Stateable**: `ActiveRecord::Rollback` raised from
  an `after_lock` / `after_transition` hook did nothing when the call was nested
  inside a caller's own transaction — a bare `transaction` joins the enclosing
  one and Rails swallows `Rollback` without rolling anything back. Both open a
  savepoint now (`requires_new: true`), so the documented abort works: Lockable
  no longer leaves a row locked in the database while reporting `false` in
  memory (with `lock_access!`'s idempotency guard then making every retry a
  no-op), and Stateable no longer commits a state change its hook asked to
  abort. Stateable's `<event>!` also took its return value from `update!`, which
  runs *before* the hook, so an aborted transition reported success —
  `raise unless ticket.archive!` never fired and `transition_all` counted a row
  it had rolled back. It reports `false` now, which `transition_all` treats as
  the documented failed-record signal. Note `transition_all` opens one savepoint
  per record. (#96)
- **Support::ErrorEnvelope**: the `render_error` lookup was public-only, but
  `render_error` is very often declared under `private` — the idiomatic way to
  keep a controller helper from becoming a routable action. Those overrides were
  silently ignored and the gem's inline envelope rendered instead, so an app
  rendering RFC 9457 problem+json got the wrong shape for every Authorizable
  403, WebhookVerifiable 401, Throttleable 429 and CursorPaginatable 400, with
  no error or warning. Now `respond_to?(:render_error, true)`, the spelling
  Authorizable already used for `current_user`. Controllers::Deprecatable keeps
  its own copy of that check before rendering a sunset 410, and it had the same
  blind spot — a private `render_error` with no response object skipped the 410
  and served the sunset action. (#98)
- **Controllers::Deprecatable**: `deprecate_actions` mutated the caller's own
  `Time`. `Time#utc` is an alias of `#gmtime` and converts the receiver IN
  PLACE, so a host passing a frozen constant (`SUNSET = Time.new(...).freeze`)
  got a `FrozenError` while the controller class body was still loading — the
  app would not boot — and an unfrozen `Time` was silently rewritten to UTC
  behind the caller's back. Now `getutc`. (#99)
- **Controllers::Filterable**: a boolean `false` read as "filter not supplied",
  so `filter_by :active` could never select the inactive rows — `false.blank?`
  is true, the rule was skipped and the UNFILTERED relation came back. Only JSON
  request bodies were affected; a query string carries the String `"false"`,
  which is not blank. Everything genuinely empty — `nil`, `""`, `"   "`, `[]`,
  `{}` — is still skipped, and in `scope:` mode (which discards the value) an
  explicit `false` still means "do not apply this scope". (#100)
- **Models::Stateable**: `transition_all` silently skipped rows whose state is
  NULL. `where.not(state: to)` compiles to `NOT (state = 'x')`, which SQL
  three-valued logic evaluates to NULL — never TRUE — for a NULL state, so those
  rows were dropped from the batch and from the returned count even though they
  ARE eligible (`may_<event>?` returns true for them and the per-record
  `<event>!` succeeds). The predicate is NULL-safe now. (#101)

### Internal
- **Specs**: the Aliasable join-alias SQL assertion accepts both the Rails 8.1
  `AS`-qualified table alias and the older unqualified form, so the suite passes
  on Rails 8.1 — unblocking the pending Rails 8.1 dependency bumps. No library
  change. (#91)

## 1.28.3 (2026-09-16)

Three merged PRs from the September loop (#41, #43, #52), shipped as a patch at
the maintainer's request: a SoftDeletable bug fix (`restore_all` /
`really_destroy_all` dropped the caller's own predicate on the soft-delete
column), a ColumnGuard change (every missing column reported in one error with
one migration command) and an additive SoftDeletable `cascade:` option for
has_many / has_one dependents. No new migrations or runtime dependencies.
1396 examples, 0 failures.

### Fixed
- **Models::SoftDeletable**: `restore_all` and `really_destroy_all` now honour a
  caller's predicate on the soft-delete column. Both used to `unscope` the
  column outright to peel off the default scope's `deleted_at IS NULL`, which
  also dropped `deleted_within(1.hour)` / `where(deleted_at: range)` /
  `only_deleted` — so `User.deleted_within(1.hour).restore_all` restored the
  whole trash can and `only_deleted.really_destroy_all` widened to the whole
  relation. Only the default scope's own predicate is peeled now; predicates on
  other columns (a host model's own `default_scope` included) are untouched. The
  scopes themselves still unscope the column: chain `soft_deleted.where(...)`,
  not `where(...).soft_deleted`. (#41)
- **Models::Anonymizable**: the stamp column's migration hint now carries its
  type (`anonymized_at:datetime`). (#43)

### Changed
- **Support::ColumnGuard**: a macro that finds several missing columns now
  reports them all in one `ArgumentError` — `'street', 'city' and 'zip' do not
  exist …` — with a single combined migration command
  (`bin/rails generate migration AddAddressableColumnsToUsers street:string
  city:string zip:string`) instead of failing boot once per column. Single-
  column wording and generator name are unchanged. (#43)

### Added
- **Models::SoftDeletable**: `soft_deletable_by … cascade: %i[comments cover]`
  soft-deletes has_many / has_one dependents with the record (same
  transaction, same timestamp, through their own `soft_delete!` so hooks and
  nested cascades run) and restores exactly those on `restore!` — a dependent
  deleted independently earlier stays deleted. New `soft_delete!(at:)` keyword.
  With a cascade configured, `soft_delete_all` / `restore_all` take the
  per-record path. `belongs_to`, HABTM and `:through` are rejected at class
  load; the target model must include SoftDeletable (checked at class load when
  it already resolves, otherwise on the first cascade). (#52)

### Notes
`cascade:` is off by default — models without it behave exactly as before.
`restore!` matches cascaded dependents by the parent's exact `deleted_at`, so
give the columns `precision: 6` (the Rails 7 default) if two parents may be
deleted within one second. With a cascade configured the single-`UPDATE` fast
paths of `soft_delete_all` / `restore_all` are disabled (a bulk `UPDATE` cannot
follow associations). Anything matching `/does not exist/` on a one-column
ColumnGuard failure still matches — only the several-columns wording and
generator name changed. The README's "use instead" table no longer lists
association-cascade soft delete as a reason to reach for paranoia / discard.

## 1.28.2 (2026-09-11)

Six merged enhancement PRs from the September loop (#42, #84, #59 via #90, #80,
#81, #82), all additive and column-free: ErrorHandleable rescues 14 exceptions
instead of 3 and instruments every handled error, CursorPaginatable cursors can
be HMAC-signed, Sortable applies a drag-and-drop order in one UPDATE, Sluggable
gains slug candidates / word-boundary truncation / forced regeneration, and
Sequenceable can defer numbering until an invoice is finalized. No new
migrations or runtime dependencies. 1360 examples, 0 failures.

### Added
- **Controllers::ErrorHandleable**: the exception map grows from 3 to 14 —
  `ActiveModel::ValidationError`, `RecordNotSaved`, `RecordNotDestroyed` (422),
  `StaleObjectError`, `RecordNotUnique`, `InvalidForeignKey` (409),
  `UnpermittedParameters`, `BadRequest`, `ParseError` (400),
  `InvalidAuthenticityToken` (422) and `UnknownFormat` (406). Statuses follow
  Rails' `rescue_responses`; database/parser-level errors render generic
  messages so SQL, schema names and request input never leak. New
  `handle_errors only:/except:` macro trims the map without touching a host
  `rescue_from`; `error_handleable_keys` lists the active keys. (#42)
- **Controllers::ErrorHandleable**: every handled error instruments
  `handled_error.concerns_on_rails` (controller, action, code, status, message,
  exception) via the public `on_handled_error(key, error, status:, message:)`
  override point — report some codes to the error tracker, let the rest stay
  quiet. (#84)
- **Controllers::CursorPaginatable**: `cursor_paginate_by … signed: true` (or a
  String key / callable) appends a URL-safe HMAC-SHA256 to every cursor and
  rejects tampered, mis-signed or unsigned tokens with the usual 400, so
  clients can no longer hand-craft page positions. Unsigned stays the default.
  (#59, merged via #90)
- **Sortable (model)**: `Model.reposition!(ids, missing: :append | :raise)`
  applies a drag-and-drop id order as positions in one `UPDATE … CASE` inside
  the current relation (unlisted rows appended or raised, foreign/duplicate ids
  rejected, String ids cast, `:desc` lists inverted). Returns the count. (#80)
- **Sluggable**: `candidates:` (friendly_id slug candidates tried in order
  before the uuid fallback; regeneration still keyed to the primary field),
  `max_length:` (word-boundary truncation, suffix appended after) and
  `regenerate_slug!` (rebuild from the current source even over a
  hand-assigned slug). (#81)
- **Sequenceable**: `assign: :manual` defers numbering until `assign_<field>!`
  (idempotent — `true` when assigned, `false` when already numbered; `save!`s
  persisted records, leaves new ones for the caller's save), plus
  `<field>_assigned?` and a `pending_<field>` scope. Numbering then follows
  finalization order; `reset:` periods still come from `created_at`. (#82)

### Notes
Apps that include ErrorHandleable now get 11 more exceptions rescued into JSON
4xx responses. One that relied on, say, `StaleObjectError` propagating to its
error tracker should add `handle_errors except: :stale_object` (or `only:` the
original trio) — or override `on_handled_error` to report the codes it cares
about. Exceptions are registered by name, so a class a given Rails version
lacks is simply never matched. Turning on `signed:` invalidates in-flight
unsigned cursors (there is no mixed mode by design), so clients restart from
the first page. `reposition!` writes positions with `update_all` and therefore
bypasses acts_as_list's per-row callbacks by design.

## 1.28.1 (2026-09-07)

One additive Paginatable option (#89): `pagination_meta` can now publish the
page window a pagination bar needs — first, last and N pages either side of the
current page — instead of leaving every client to compute it from
`total_pages`. Opt-in, controller-only, no extra query, and existing responses
are byte-for-byte unchanged. 1314 examples, 0 failures.

### Added
- **Controllers::Paginatable**: `paginate_by window: 3` adds a `pages:` key to
  `pagination_meta` — the first page, the last page, and N pages either side of
  the current one, with the Symbol `:gap` standing in for each run left out
  (`[1, :gap, 44, 45, 46, 47, 48, 49, 50, :gap, 100]`) — enough to render a
  `1 … 44 45 46 [47] 48 49 50 … 100` bar straight from the meta Hash. Opt-in:
  without `window:` the key is absent entirely (not `nil`), so no existing
  meta Hash or serialized body changes shape, and `meta.key?(:pages)` is a
  clean probe. The window is arithmetic over the `total` already counted, so it
  costs no extra query on either the memoized `paginated` path or the fresh
  `pagination_meta` one. A jump of exactly two pages is filled with the page it
  would have hidden (`1 2 3`, never the wider `1 … 3`), and a `?page=` past the
  last page windows around the last page as `rel="prev"` already does.
  `window:` is validated at declaration — a non-negative Integer, or
  `nil`/`false` to disable; `0` yields first, current and last only. Headers
  and `Link` rels are unchanged: `pages:` is body-only by design. (#89)

### Internal
- `set_pagination_headers` no longer splats the memoized meta Hash, which
  raised `unknown keyword: :pages` once that Hash could carry the window; the
  four header values are passed explicitly.
- README's advertised example counts were stale (1,160 and 1,303) and now read
  1,314.

## 1.28.0 (2026-09-06)

Pagination is the theme: the four-PR Paginatable stack (#40, #45, #62, #83)
from the September enhancement loop. Paginatable now paginates in-memory
collections, both paginators emit RFC 8288 `Link` headers, results that were
already paginated upstream can pass `total:`, and the page / per-page parameter
names (including JSON:API's `page[number]` / `page[size]`) are configurable.
Controller-only: no new columns, migrations or runtime dependencies. 1303
examples, 0 failures.

### Added
- **Controllers::Paginatable**: `paginated` / `pagination_meta` accept in-memory
  collections — an `Array`, `Set`, `Range` or any other non-Hash `Enumerable` —
  not only ActiveRecord relations. The collection is materialized once, the
  total is its size and the current page comes back as an `Array` with the same
  `X-Total-Count` / `X-Page` / `X-Per-Page` / `X-Total-Pages` headers and
  memoized meta. Relations still paginate in SQL. A `Hash`, `nil` or a
  non-collection raises `ArgumentError` naming the class received. (#40)
- **Controllers::Paginatable / CursorPaginatable**: RFC 8288 `Link` response
  header — `first`/`prev`/`next`/`last` page URLs for Paginatable, `next`
  (+ `prev` in bidirectional mode, `first` once a cursor is in play) for
  CursorPaginatable — rebuilt from the current request with every other query
  param preserved and appended to any existing `Link` header. Opt out with
  `link_header: false` on either macro. Backed by the new shared
  `Support::LinkHeader`. (#45)
- **Controllers::Paginatable**: `paginated(collection, total:)` /
  `pagination_meta(total:)` for collections that are already one page — an
  external API's or search service's page N plus its total: nothing is sliced
  or counted, and `total` drives the `X-*` headers and the `Link` header.
  `total:` must be a non-negative Integer. (#62)
- **Controllers::Paginatable**: `paginate_by page_param:` / `per_page_param:`
  (a top-level name or a nested path such as `%i[page number]`) and
  `style: :jsonapi` (`?page[number]=&page[size]=`); explicit `*_param:` options
  win over the style, anything else raises at declaration. Readers dig the path
  through `ScalarParam`, so a scalar where a Hash is expected falls back to the
  default instead of raising. The `Link` header URLs are rebuilt under the
  configured names (nested paths Rack-encoded, sibling keys preserved). (#83)

### Notes
The `Link` header is **on by default**, so every non-empty paginated response
grows by one header. Its URLs are built from `request.base_url` + `request.path`,
i.e. whatever host Rails sees — behind a proxy configure `trusted_proxies` /
forwarded headers, or pass `link_header: false`. The `X-*` headers are
unchanged either way, and the existing `?page=&per_page=` behaviour is
byte-for-byte the same when no `page_param:` / `per_page_param:` / `style:` is
given.

### Internal
- New `Support::LinkHeader` (autoloaded): `available?(controller)` — a request
  exposing `base_url` / `path` / `query_parameters` (the dependency-free
  `FakeController` has none, so emission is silently skipped); `url_for(request,
  drop:, **overrides)` — Rack nested-query encoding, nested params survive, Hash
  override values deep-stringified, `nil` / `drop:` removes a key;
  `append(response, rels)` — never clobbers an existing `Link`.
- `Paginatable.paginate_by` moved into `module ClassMethods` alongside its new
  private helpers (RuboCop scope rule; the Stateable precedent).
- Development dependencies: simplecov `~> 1.1`, sqlite3 `~> 2.9.6`, rubocop
  `~> 1.89`; GitHub Actions `checkout` v7, `configure-pages` v6, `deploy-pages`
  v5, `upload-pages-artifact` v5. The lockfile now resolves `permittable` 0.2.0
  (the `~> 0.1` runtime pin is unchanged).

## 1.27.0 (2026-08-29)

Scope-name collisions finally have an escape hatch on the eight concerns whose
generated scope names can collide (Activatable, Expirable, Lockable, Stateable
and Anonymizable already had it; Publishable, SoftDeletable and Schedulable
join them here), and the 1.22 batch-operation contract reaches five more
concerns. No new columns, migrations or dependencies. 1257 examples, 0
failures.

### Added
- **Models::Publishable / SoftDeletable / Schedulable**: `prefix:`/`suffix:` on
  `publishable_by` / `soft_deletable_by` / `schedulable_by` rename the generated
  scopes, so a model can include SoftDeletable (`.active`) alongside Activatable
  or Expirable (also `.active`) without one silently clobbering the other. With
  no affix passed the scope names, default scopes and emitted SQL are unchanged.
  `prefix: true` (use the configured field name), previously honoured only by
  Stateable, now works on every affixing concern.
- **Models::Publishable**: `publish_all` / `unpublish_all`. `publish_all` targets
  every not-currently-published row — *including scheduled ones*, whose future
  timestamp it overwrites; chain the draft scope (`Post.draft.publish_all`) to
  narrow it, which composes because the predicate is built against the current
  relation rather than routed through the field-unscoping `unpublished` scope.
  The flip side: on a model with `default_scope: true` the relation is already
  narrowed to published rows, so a bare `Post.publish_all` matches nothing —
  chain `.draft` or `.unpublished` (both unscope the column themselves). Both
  verbs respect the relation, return an Integer count, and run in a
  transaction.
- **Models::Expirable**: `expire_all(time = Time.zone.now)`.
- **Models::Activatable**: `activate_all` / `deactivate_all`.
- **Models::Lockable**: `unlock_expired` — clears `locked_at` and zeroes the
  attempts counter on every row whose `unlock_in` window has elapsed, mirroring
  `unlock_access!`. Returns 0 without querying when `unlock_in` is nil.
- **Models::Stateable**: `transition_all(event)` — runs one declared transition
  across the relation, skipping (not failing) records the guard rejects.
  Deliberately has no single-UPDATE fast path: the per-record path runs
  validations through `update!` and a bulk UPDATE would skip them.

### Notes
Validation semantics of the new batch verbs (`publish_all`, `unpublish_all`,
`expire_all`, `activate_all`, `deactivate_all`, `unlock_expired`): each
collapses to a **single `UPDATE`** — one SQL statement for the whole batch —
only when the host model declares **no validations** (and has overridden
none of the concern's hooks/bang methods; see the per-concern docs for the
exact method list). "No validations" means neither `validates` /
`validates_with` **nor** a custom `validate :method` / `validate do … end` —
the latter registers only a validate callback and leaves `validators` empty,
so it is detected through `_validate_callbacks` rather than `validators`.
It also means **no association carrying the default autosave validation**: a
bare `has_many`/`has_one` registers a `validate_associated_records_*` callback,
so in practice most models with associations take the streaming per-record
path. That is deliberate — the gate errs toward the path that honours the
rollback contract — but it means the single-`UPDATE` optimisation applies to
simple models, not to every model that merely omits `validates`.
`unlock_expired` is exempt from the validations check because
`unlock_access!` writes via `update_columns`, which always skips validations,
so its two paths are already equivalent. On a model that declares any
validation, five of these verbs (`publish_all`, `unpublish_all`, `expire_all`,
`activate_all`, `deactivate_all`) instead stream the relation record-by-record
inside a transaction, calling the same guarded bang/update method a single
record would use; a record that fails to save raises
`ActiveRecord::RecordNotSaved` and rolls the **entire batch** back — nothing
partially commits.

The single-`UPDATE` path writes `updated_at` (`updated_on` too, when present)
alongside the concern's own column whenever the model has that column and
`record_timestamps` is on, so the fast and slow paths agree — the same thing
Rails' `touch_all` and `update_counters(touch:)` do. `unlock_expired` is
exempt here as well: it mirrors `unlock_access!`, which writes via
`update_columns` and deliberately does not touch timestamps.

`transition_all` also always takes the per-record path, regardless of
validators — for the same underlying reason (validations must run) — but its
failure mode is different, not the same: the per-record path calls the
guarded `<event>!`, which calls `update!`, and `update!` raises
`ActiveRecord::RecordInvalid` **directly** on a validation failure. That
exception propagates straight out of the batch loop, never reaching the
`RecordNotSaved` branch the other five verbs use. Code that rescues
`RecordNotSaved` around a `transition_all` call will not catch a failed row —
rescue `RecordInvalid` there instead.

One residual, deliberate divergence survives on the fast path: like every
`*_all` method in Rails, the single-UPDATE path does not fire host-defined
`before_save`/`after_save` callbacks (only the concern's own
`before_*`/`after_*` lifecycle hooks are checked when deciding whether the
fast path applies at all). If your model relies on `before_save`/`after_save`
for side effects, either add a validation (forcing the slow, per-record path)
or call the bang method in a loop.

### Internal
- New `Support::Affix` (affixed-name computation, `prefix: true` normalization,
  and the guarded scope capture/retirement used by the three newly affixable
  concerns) replaces six duplicated implementations across Activatable,
  Expirable, Lockable, Anonymizable, Stateable and Storable.
- New `Support::BatchOps`: the whole fast-path safety decision
  (`fast_path?` = hooks/bang methods unoverridden AND no declared validations,
  detected through both `validators` and `_validate_callbacks`), the
  ownership-only half (`unoverridden?`, for the two concerns whose per-record
  path writes via `update_column(s)` and so needs no validations gate), the
  `updated_at`/`updated_on` bulk-write payload helper (`with_timestamps`), and
  the transactional `find_each` runner. SoftDeletable's `soft_delete_all` /
  `restore_all` now route through it, so the contract has one definition.
- Retiring a default-named scope is guarded three ways — the name must have been
  recorded by the concern, be owned by the class's own singleton, and still be
  the exact method captured — so a model's own override survives and a parent's
  scopes are never removed from a subclass (that case raises with a pointer to
  the parent).

## 1.26.0 (2026-08-24)

A fixes-and-performance round from a full audit of the 25 model concerns: one privacy bug (Anonymizable left Encryptable blind-index fingerprints queryable after erasure), four silent-misbehavior fixes, five query-count reductions, and three hardening changes. No new concerns. 1173 examples, 0 failures.

### Fixed
- **Models::Anonymizable × Encryptable**: `anonymize!` writes via `update_columns`, which skips `before_save` — so Encryptable's blind-index refresh never ran and the `<field>_bidx` column kept the deterministic fingerprint of the ERASED value: `find_by_<field>(old_pii)` still resolved the record after erasure. The erasure payload now rewrites the blind-index column in the same single UPDATE (the fingerprint of the anonymized value; nil when the strategy nullifies), so the erased value stops resolving.
- **Models::Publishable**: `publish_at!(1.day.from_now)` on a BOOLEAN publishable column now raises `ArgumentError` — the Time used to cast to `true` and silently publish NOW instead of scheduling (a boolean column cannot represent a future publish; use `publish!`/`unpublish!` or a datetime column).
- **Models::Monetizable**: `subunit_to_unit:` is coerced to Integer at the macro. A String like `"100"` passed the old `.to_i.positive?` validation but was stored raw — the writer's `BigDecimal * "100"` raised TypeError (swallowed to nil by the form-garbage rescue, silently nil-ing every assignment) and the reader's division raised outright.
- **Models::Taggable**: input containing the delimiter now splits into multiple tags eagerly and identically everywhere — `add_tags("a,b")` adds "a" and "b"; `tag_list=`, `remove_tags`, and `tagged_with?` (AND semantics, mirroring the class-level scope) agree. A tag can never survive with the delimiter inside it (the column format cannot escape it), so pre-1.26 such input silently split on the NEXT normalize pass instead.
- **Models::Sortable**: `sortable_by` raises `ArgumentError` on unknown trailing options (a typo'd `ad_new_at:` used to vanish into `**field_options`), on a multi-pair Hash (only the first pair was read), and on an invalid direction (previously coerced to `:asc` silently — reordering the whole default scope without a whisper).

### Changed
- **Models::Stateable**: `stateable_by` validates its options — unknown keys raise (previously ignored silently). New `lock: true` option: guarded `<event>!` transitions take a row lock (`SELECT ... FOR UPDATE`) and re-check the guard against the fresh row, closing the check-then-write race where two concurrent transitions both passed the in-memory guard. Off by default; requires a clean record (`with_lock` reloads) and costs a SELECT per transition.
- **Models::Sluggable**: `sluggable_by ..., scope:` accepts an association name (`scope: :account`) — friendly_id resolves association scopes itself, but ColumnGuard rejected them as missing columns. Column scopes (`scope: :account_id`) validate exactly as before.
- **Models::SoftDeletable**: `deleted_within` emits a table-qualified Arel predicate, so the scope stays unambiguous inside joins against tables sharing the column name.

### Performance
- **Models::CounterCacheable**: counter adjustments are grouped per (parent class, parent id) and flushed as ONE `update_counters` UPDATE — a model with sibling counters on the same parent (`comments_count` + `approved_comments_count`) used to issue one statement per rule per save. A reparent stays at one UPDATE per parent, both counters batched.
- **Models::Anonymizable**: `anonymize_all!` streams in PK batches (`find_each`) instead of loading the whole relation, filters already-stamped rows DB-side, and skips the per-record `reload` (batch instances are discarded) — two queries saved per record on large erasure jobs.
- **Models::SoftDeletable**: the `soft_delete_all` / `restore_all` slow paths stream via `find_each` with DB-side filtering instead of `to_a`-loading the relation (memory-bounded; the Integer-count contract, rollback semantics, and the single-UPDATE fast path are unchanged).
- **Models::Sequenceable**: creates no longer run the `exists?` probe after computing MAX+1 — within one consistent read MAX+1 cannot be taken, so the probe re-verified a tautology on EVERY create (and could not close the concurrent-insert race anyway; the scoped unique index does, per the module docs). One query saved per create.
- **Models::Taggable**: `all_tags` dedupes DB-side (`where.not(nil).distinct.pluck`), so identical tag strings ship over the wire once instead of once per row.

### Internal
- Regression specs for every fix — the Anonymizable blind-index pair doubles as the previously-missing Encryptable-composition coverage; CounterCacheable gained SQL statement-count specs; Sequenceable gained a no-probe query-count spec. Sluggable's `class_methods do` converted to a real `ClassMethods` module (the Stateable precedent).

## 1.25.0 (2026-08-16)

One new controller concern — Permittable, typed/validated params contracts with a boot-time schema-drift guard — developed here and shipped as the standalone [`permittable` gem](https://rubygems.org/gems/permittable) (new runtime dependency; `ConcernsOnRails::Controllers::Permittable` is an alias). 1160 examples, 0 failures.

### Added
- **Controllers::Permittable**: declarative, typed params contracts ("strong parameters with types, validation, and drift detection"). `permit_params *actions, root:, model:, unknown:, enforce:` declares a per-action contract (repeatable; no actions = catch-all; last matching rule wins; inherited copy-on-write) whose block DSL (`required`/`optional`/`array`, nested blocks) types every field (`:string :integer :float :decimal :boolean :date :datetime`) and validates it (`in:`, `format:`, `length:`, `normalize:` presets/Proc, `default:` — itself contract-checked at class load — and custom `validate:` with symbol violation codes). `permitted_params` returns the cast/validated/defaulted hash (lazy; `enforce: true` moves the check to a before_action); violations raise `InvalidParameters`, auto-rescued into the shared ErrorEnvelope as 422 (400 for a missing `root:` key) with machine-readable `details: [{ param: "user.age", code: "inclusion" }]`, and instrument `invalid_parameters.concerns_on_rails`. Coercion is deliberately STRICT (no ActiveModel::Type leniency — `"abc"` is never `0`, `?age[]=1` type confusion is a violation, not a 500); `nil`/`""` are ABSENT (absent optionals are omitted, so partial updates never nil-out columns). The headline: `model:` enables the **schema-drift guard** — every non-`virtual:` scalar field is checked against the model's columns via Support::ColumnGuard at controller class load, so a column dropped by a migration fails the deploy (with the migration-hint error + `virtual: true` escape hatch), not the request. `unknown: :error/:log` polices undeclared keys at every nesting level (Rails' routing keys exempt at top level); `sensitive: true` registers fields with the gem-wide filter_parameters registry (the Encryptable pipe). Output reshaping replaces params-mutating before_actions safely: per-field `transform:` (a callable applied AFTER cast + validation — `->(v) { v.split(",") }`; defaults and absent fields untouched, partially-invalid arrays never transformed) and a once-per-contract `finalize do |p| ... end` that runs only when every field validated, executes on a bare runner (controller state unreachable — contracts stay pure), must return the final Hash, and gets `violate!(param, code)` — record one violation and halt — as the cross-field validation seam. The request's `params` is never mutated.

### Changed
- **Permittable extracted into the standalone [`permittable` gem](https://github.com/VSN2015/permittable)** (new runtime dependency, `~> 0.1`, published on [rubygems.org](https://rubygems.org/gems/permittable) — this version resolves against permittable 0.1.2). `ConcernsOnRails::Controllers::Permittable` is now an alias for `::Permittable` — the include path, macro, helpers, and error classes are unchanged, and the concerns_on_rails spec suite runs against the alias as a compatibility suite. The gem's `sensitive:` registrations are routed into ConcernsOnRails' shared filter_parameters registry, so Permittable params and Encryptable attributes share one filter. The instrumentation event is now the gem's `invalid_parameters.permittable` (was `invalid_parameters.concerns_on_rails`; Permittable never shipped in a release, so nothing published breaks).

### Internal
- `spec/support/integration_harness.rb`: `dispatch` accepts `params:` (form-encoded request body) so specs can exercise real `ActionController::Parameters` bodies.

## 1.24.0 (2026-08-15)

A developer-experience wave from the 2026-08-15 usability review: leaner install, lazy loading, teaching errors, and one-initializer store configuration. No behavior changes for configured concerns. 1084 examples, 0 failures.

### Changed
- **Dependencies**: the gem now depends on `actionpack` / `activerecord` / `activesupport` instead of the full `rails` meta-gem (API-only hosts stop pulling Action Cable / Mailbox / Text), and the `acts_as_list` constraint is `>= 0.7.5, < 2` — the old `~> 0.7.5` pin was an unresolvable Bundler conflict for any app already on acts_as_list 1.x. Suite verified against acts_as_list 1.2.6.
- **Lazy loading**: `require "concerns_on_rails"` no longer eagerly loads all 40 concern/support files — everything is autoloaded on first constant reference, and `friendly_id` / `acts_as_list` load only when Sluggable / Sortable is actually used (a missing gem raises `ConcernsOnRails::MissingDependency`, a `LoadError` subclass whose message names the Gemfile line to add). The pre-1.6 top-level aliases (`ConcernsOnRails::Sluggable`, …) keep working, now resolved lazily via `const_missing`.
- **Support::ColumnGuard** (all model concerns): the missing-column `ArgumentError` now teaches the fix — it appends a ready-to-paste `bin/rails generate migration ...` command carrying the concern's expected column type (e.g. `AddDeletedAtToArticles deleted_at:datetime`; token/slug columns suggest `string:uniq`, Encryptable blind-index columns `string:index`).

### Added
- **`ConcernsOnRails.setup`**: gem-wide configuration entry point (`lib/concerns_on_rails/configuration.rb`). First setting: `config.cache_store` — a store or a Proc (e.g. `-> { Rails.cache }`) used as the fallback store by `Controllers::Throttleable` and `Controllers::Idempotentable`, so one initializer line replaces per-controller `self.throttleable_store = ...` / `self.idempotency_store = ...` wiring. A class-level store still wins; with neither configured the concerns raise exactly as before.

## 1.23.0 (2026-07-26)

Two new model concerns — the roadmap picks after 1.22's fixes round: the right-to-erasure capability that completes the sensitive-data suite, and the concern-aware deep copy that makes "duplicate this invoice" safe next to unique slugs, tokens, and sequence numbers. 1075 examples, 0 failures.

### Added
- **Models::Anonymizable**: declarative right-to-erasure ("GDPR-lite") for personal data — the fourth member of the sensitive-data suite (Maskable masks display, Sanitizable strips HTML, Encryptable protects at rest; Anonymizable DESTROYS). `anonymizable *fields, with:` declares an erasure strategy per field group (repeatable; rules merge): presets `:nullify`, `:redact`, `:hash` (SHA-256 — deterministic pseudonymization, joins keep working), `:email` (random unique `anon-…@anonymized.invalid`, so NOT NULL + unique email columns survive erasure), `:random_hex`, or a callable (`->(value)` / `->(value, record)`); presets pass nil through untouched. `anonymize!` runs `before_anonymize` + ONE `update_columns` UPDATE + `after_anonymize` in a single transaction — deliberately skipping validations (erasure must not be blocked by a presence check) and callbacks (nothing may copy the old values elsewhere; Auditable's capture hook is the canonical example) — then reloads. Values serialize through the model's attribute types, so a field that is also `encryptable` stores a fresh ciphertext envelope of the anonymized value, never plaintext (spec-verified). When an erased field is also `auditable_by`, the audit column (which holds its plaintext history) is cleared in the same UPDATE (`clear_audit_trail: false` opts out). `stamp:` column (default `:anonymized_at`; `false` opts out) powers `anonymized?`, the `anonymized`/`not_anonymized` scopes (affixable via `prefix:`/`suffix:`), and the idempotent batch `anonymize_all!` (Integer count, skips stamped records — the 1.22 batch contract). Macro-time `ArgumentError` validation for fields, presets, callables, and columns. Zero new dependencies.
- **Models::Duplicable**: concern-aware deep copy ("clone this invoice/template"). A bare AR `dup` copies identity-bearing columns — slug, API token, invoice number, audit trail, even `created_at` (which AR preserves on save when present) — so naive copies collide with unique indexes or lie about their history. `duplicate` (unsaved) / `duplicate!(overrides)` (saved, one transaction, autosaved children) blank exactly those columns automatically: timestamps, Sluggable's slug, Tokenizable/Hashable columns, Sequenceable sequence + `into:` columns, Auditable's trail (the copy inherits no history; its own creation is then audited normally), SoftDeletable's timestamp (a copy of trash is live), and Lockable's attempts (0) / locked_at (nil) — each concern regenerates fresh values on the copy's save. Business state (Publishable/Stateable/…) is deliberately NOT auto-reset — list it in `reset:`. `duplicable_by associations:, reset:, suffix:` (optional — bare include works): the association allow-list is validated at macro time (declared-before, the CounterCacheable convention); `has_many`/`has_one` children deep-copy — a child whose class also includes Duplicable copies via ITS OWN rules, so nested graphs stay declarative; `has_and_belongs_to_many` re-links the same records; `belongs_to` and `has_many :through` are rejected with explanations. `suffix: { title: " (copy)" }` appends to present values; `on_duplicate(copy)` is the override hook. Zero new dependencies.

### Internal
- Top-level aliases `ConcernsOnRails::Anonymizable` / `ConcernsOnRails::Duplicable` registered alongside the existing set; docs site pages + registry entries added for both concerns.

## 1.22.0 (2026-07-26)

A fixes-and-optimizations release driven by a full-library review of all 40 concerns: one data-loss bug, three request-crashing 500s verified through real ActionController dispatch, security headers restored on rescued error responses, a fail-open authorization path closed, and the gem's largest performance defect (unmemoized PBKDF2 per encrypted-value access) eliminated. 1031 examples, 0 failures.

### Fixed
- **Models::SoftDeletable**: `really_destroy_all` now hard-deletes only the records matching the calling relation (soft-deleted included) — previously it ran `unscoped.delete_all` and deleted the ENTIRE table regardless of scope (`User.where(account_id: 1).really_destroy_all` wiped every account). Note `unscope` also drops a caller's own predicate on the soft-delete column, so `only_deleted.really_destroy_all` widens to the whole relation — use `soft_deleted.delete_all` to purge trash.
- **Controllers::Includable**: sparse fieldsets (`?fields[articles]=id,title`) no longer 500 — in a real controller `params[:fields]` is an `ActionController::Parameters`, which has no `each_with_object`; every documented fieldsets request raised `NoMethodError`. Verified through a new real-ActionController integration harness.
- **Controllers::Paginatable / CursorPaginatable**: `?page[]=1`, `?per_page[x]=5` and friends no longer 500 — untrusted param reads route through the new `Support::ScalarParam` (Filterable's guard, now shared; Filterable also rejects arrays *containing* nested hashes, the `?status[][x]=1` shape).
- **Controllers::SecureHeadable**: security headers are now also applied via `prepend_before_action` — Rails skips `after_action` callbacks entirely when `rescue_from` handles an exception, so every handled 404/422/500 previously shipped with NO security headers. (Opting out now requires `skip_before_action :apply_secure_headers` alongside the existing `skip_after_action`.)
- **Controllers::Cacheable**: `no_store` policies are likewise applied early, so rescued error responses on `no_store` endpoints carry `Cache-Control: no-store`; positive freshness deliberately stays post-action (a rescued 500 must never become CDN-cacheable). `stale_resource?` no longer writes ETag/Last-Modified validators for unsafe (non-GET/HEAD) requests, and the 304 path is a single write.
- **Controllers::Authorizable**: fails CLOSED — a denial that cannot be rendered (no response object) now raises instead of silently letting the action run; `require_role` supports actors whose role method returns an Array (`roles: ["admin"]` previously stringified and was always denied).
- **Controllers::Localizable**: regional locales match — `Accept-Language: fr-CA` now tries the full tag before falling back to the primary subtag (previously the region was discarded, so `available: [:"fr-CA"]` could never match).
- **Controllers::Throttleable**: the first-hit seed uses `unless_exist:` so two concurrent first requests can't under-count the window; a nil/blank discriminator (e.g. `-> { current_user&.id }` on an anonymous request) raises instead of collapsing every client into one shared bucket.
- **Controllers::Idempotentable**: the 409 conflict's `Retry-After` reports the remaining lock time (from the claim's `claimed_at`) instead of the full `lock_ttl`.
- **Controllers::Deprecatable**: `link:`/`successor:` values are validated against control characters and `<`/`>` at macro time (Link-header injection).
- **Support::ColumnGuard** (all 24 model concerns): macros no longer raise when the schema is unreachable — models using these concerns previously could not even load without a migrated database, breaking `db:create`, fresh `db:migrate`, `assets:precompile`, and CI bootstrap. Validation is skipped (never silently for a *reachable* schema with a missing column) and the guard is shared with CounterCacheable/Aliasable/Storable, which had each hand-rolled their own.
- **Models::Sortable**: a bare `sortable_by` no longer crashes with `NoMethodError` (uses the documented `:position` default); the `default_scope` no longer re-validates the schema on every relation construction; new `default_scope: false` opt-out with a `sorted` scope for explicit ordering.
- **Models::Monetizable**: the money setter casts garbage input (`"abc"`, `""`) to nil — ActiveModel convention — instead of raising `ArgumentError` out of a form assignment.
- **Models::Encryptable**: `where_<field>(nil)` / `find_by_<field>(nil)` return `none`/nil instead of matching every row without a fingerprint; encrypted field names now register with Rails' parameter filtering through a live registry + railtie (`before: "active_record.set_filter_attributes"`), so redaction works with boot-time snapshots (ActiveRecord `filter_attributes`, lograge-style initializers) and lazily-loaded model classes.
- **Models::Sequenceable**: with `reset:` enabled, `created_at` is pinned to the period-anchor instant during `before_create`, so a row can no longer be numbered for one year/month/day but timestamped into the next.
- **Models::Sluggable**: the slug column itself is validated at macro time (a missing `slug` column previously failed at first save with an opaque friendly_id error).
- **Models::Schedulable**: `reschedule!` accepts either/both keywords (single-column windows no longer fabricate the missing kwarg) and raises when a value targets an unconfigured column instead of silently dropping it.
- **Models::CounterCacheable**: `touch: true` raises at macro time on Rails < 6.0 (`update_counters` lacks the option there and would read it as a column named `touch`).

### Changed
- **Models::SoftDeletable**: `soft_delete_all` / `restore_all` (and the `destroy_all` alias) now return the Integer count of records transitioned and raise `ActiveRecord::RecordNotSaved` (rolling the batch back) when a record fails — previously the rollback happened silently and the methods returned nil/records. With `touch: false` and no overridden hooks both collapse to a single `UPDATE`.
- **Models::Publishable / Stateable**: lifecycle hooks now share one transaction with the state write (SoftDeletable's pattern) — a raising `after_publish`/`after_transition` rolls the change back instead of leaving it committed with the side effect half-done. `publish_at!` now fires the publish hooks.
- **Models::Encryptable + Auditable**: the encrypted×audited overlap is rejected at macro time from BOTH declaration orders (Auditable gained the mirror guard); the per-save backstop callback is gone.
- **Models::Hashable / Tokenizable**: `regenerate_<field>!` goes through the same uniqueness path as create-time assignment (precheck + bounded retry on `ActiveRecord::RecordNotUnique` via the new `Support::UniqueRetry`) — previously one blind `update!` with no collision handling. Hashable's `type: :integer` now generates fixed-width codes (`length: 6` is always 6 digits).
- **Effective Rails support documented**: the gemspec keeps `rails >= 5.0, < 9`, but Ruby 3.2 (required) means Rails 7.0.4+ in practice; README updated accordingly.

### Performance
- **Support::Encryptor**: PBKDF2-derived keys are memoized (bounded, mutex-guarded, keyed by digest+salt+iterations) — previously EVERY encrypt/decrypt/blind-index call re-ran the 65,536-iteration KDF, turning a 200-row load of one encrypted column into seconds of key stretching. `configure_encryption` purges the cache.
- **Models::Storable**: per-record decode memoization — readers/writers/dirty-checks/validation shared one `JSON.parse` per raw column value instead of re-parsing per key access (a ten-key form save cost dozens of parses). Read-back semantics are byte-identical (pinned by spec); the native-hash column detection is now mutex-guarded and never caches a negative result taken without a reachable schema.
- **Models::Auditable**: saves that touch no tracked field skip building the changes hash (`will_save_change_to_attribute?` pre-check); `audit_trail` is memoized per raw column value (returns a fresh Array each call; entry hashes shared, treat as read-only).
- **Controllers::Paginatable**: `paginated` + `pagination_meta` (no argument) now share one memoized COUNT — the documented records+meta composition ran the identical COUNT twice. The COUNT also strips `:select` and uses `count(:all)`, so custom SELECT lists and DISTINCT relations no longer produce invalid SQL or skewed totals.
- **Models::Stateable**: the state default uses `attribute ... default:` instead of an `after_initialize` that ran for every row materialized from the database. (Edge: `Model.new(state_field => nil)` now keeps the explicit nil.)
- **Models::CounterCacheable**: `recount_counter_caches!` runs in a transaction (a crash mid-repair could previously leave every counter zeroed) and groups parents by tally value — O(distinct counts) UPDATEs instead of one per parent row.
- **Models::Normalizable / Addressable**: normalization skips fields that are not part of the current save on persisted records; `resolved_country` is memoized per raw value (was computed three times per validation cycle).
- **Controllers::Localizable / Timezoneable / Deprecatable / CursorPaginatable**: per-request memoization of the resolved locale/zone/deprecation rule; the timezone wrapper is skipped when it would be a no-op; the row-predicate adapter check is cached per model class.
- **Support::RandomValue / Money**: batched CSPRNG draws with rejection sampling (one `SecureRandom` call per token instead of per character); single-pass thousands delimiter.

### Internal
- New support modules: `ScalarParam` (shared untrusted-param coercion), `UniqueRetry` (bounded `RecordNotUnique` retry — also usable directly: `UniqueRetry.with_retries { Invoice.create!(attrs) }`), `ErrorEnvelope` (the `render_error`-or-inline dance, previously hand-copied across seven controller concerns — custom `render_error(message:, status:, code:)` overrides keep working), `FilterParameterRegistry` + `ConcernsOnRails::Railtie`.
- `ConcernsOnRails.deprecator` / `.encryption` / `.filter_parameter_registry` memoization is now thread-safe; every concern file explicitly requires the support modules it uses (files are self-contained under direct `require`).
- New real-ActionController integration harness (`spec/support/integration_harness.rb`) — the dependency-free FakeController cannot reproduce `ActionController::Parameters` or `rescue_from` semantics, which is how the fixed 500s previously stayed green; regression specs now assert mechanisms (statement counts, parse counts, KDF invocations) through real dispatch.

## 1.21.1 (2026-07-18)

Blind-index support for Models::Encryptable, making encrypted fields queryable by exact match — the follow-up promised in 1.21.0. 991 examples, 0 failures.

### Added
- **Models::Encryptable**: `blind_index:` option for exact-match lookups on otherwise-unqueryable encrypted columns. Encryption stays non-deterministic by design, so opting in with `encryptable :email, blind_index: true` maintains a deterministic keyed HMAC of the value in a companion `<field>_bidx` column and generates `find_by_<field>` / `where_<field>` / `<field>_fingerprint` class methods. `where_<field>` accepts one value, several, or an array (multiple become an IN query) and returns a plain Relation, so it chains with scopes, `.or`, and `.merge` for joins (`Order.joins(:user).merge(User.where_email(...))`). The fingerprint HMAC key is domain-separated from the AES key (a labeled-HMAC subkey via `Support::Encryptor.blind_index`), so the two are cryptographically independent while both driven from the configured key. `blind_index: { column:, expression: }` overrides the companion column and supplies a normalization callable (e.g. `->(v) { v.to_s.downcase }`) applied symmetrically on write and query for case-insensitive lookups. The index is recomputed in `before_save` only when the plaintext changes, stores `nil` for a nil value, and never contains plaintext. Macro-time `ArgumentError` validation: the blind-index column must exist, a custom `column:` cannot combine with multiple fields, and `expression:` must be callable. Key resolution was extracted to `Encryption::Config#resolve_material` so encryption and blind indexing share one path. Deterministic equality leaks (identical values share a digest) — documented; use it only for lookup keys. Zero new runtime dependencies.

## 1.21.0 (2026-07-01)

A new model concern for transparent field-level encryption — the "encrypt SSN/DOB at rest" capability the sensitive-data toolkit (Maskable, Sanitizable, Tokenizable) was missing. Hand-rolled on stdlib OpenSSL so it behaves identically on Rails 5.0–8, rather than delegating to Rails 7.1+ native `encrypts`. 978 examples, 0 failures.

### Added
- **Models::Encryptable**: transparent per-field encryption for sensitive columns (SSN, DOB, cards) — AES-256-GCM via stdlib OpenSSL, no new dependency (the crypto toolbox already proven in Controllers::WebhookVerifiable). `encryptable :ssn, :dob, type: :date, key: ...` (repeatable; per-field options) registers a custom `ActiveModel::Type` on the declared column, so reads/writes stay plaintext and the DB column holds a versioned, authenticated Base64 envelope (`ver|alg|key_id|iv|tag|ciphertext`, the 3-byte header fed to GCM as additional authenticated data). Because it is an immutable value type, dirty tracking compares the decrypted plaintext — a re-save of unchanged data is never spuriously dirtied by GCM's random IV, and an unchanged field is not re-encrypted. `type:` casts the decrypted value through the Storable caster set (`:string`/`:integer`/`:float`/`:decimal`/`:boolean`/`:date`/`:datetime`; `:decimal` precision-safe, `:datetime` UTC microseconds). Keys come from a gem-level config (`ConcernsOnRails.configure_encryption { |c| c.key = ... }`, memoized like `.deprecator`; a String / 64-hex / 32-byte-raw value or a lazy Proc, stretched via PBKDF2-HMAC-SHA256) or a per-field `key:` override; a missing key raises `MissingKeyError` at first use, never at class-load. Adds `<field>_ciphertext` (raw envelope) and `<field>_encrypted?` readers. Composes transparently: Normalizable normalizes plaintext before it is encrypted (order-independent), Maskable masks the decrypted value; declaring a field with BOTH `encryptable` and `auditable_by` RAISES (auditing would persist plaintext). Wrong key / tampered ciphertext / malformed envelope raise `DecryptionError` (never a raw OpenSSL error); `on_missing_key: :passthrough` and `raise_on_decrypt_error: false` are documented dev-only escape hatches. Non-deterministic by design, so encrypted columns are not queryable/searchable — deterministic equality lookups and multi-key rotation are planned follow-ups (the envelope already reserves the `alg`/`key_id` bytes). Zero new runtime dependencies.

## 1.20.0 (2026-06-18)

Two new concerns — the conditional counter cache the prior design panel held back as "too risky for one release" (1.19.0's notes), now shipped with the full update matrix specified and tested, plus the HTTP conditional-GET layer the API-oriented controller suite was missing. 933 examples, 0 failures.

### Added
- **Models::CounterCacheable**: conditional, denormalized association counters ("counter_culture-lite"). Rails' native `counter_cache: true` counts *every* `belongs_to` child into one column — it can't keep an `approved_comments_count` beside a `comments_count`, and offers no drift repair. Declared on the CHILD, `counter_cacheable_by :post` (repeatable; rules reassigned-not-mutated so subclasses inherit; `count:` defaults to `"<table_name>_count"`, `if:` an optional Ruby condition, `touch:` to bump the parent's `updated_at`) keeps one or many parent columns in sync. `after_create`/`after_update`/`after_destroy` adjust via `update_counters` — a single SQL `COALESCE(col,0) ± 1`, atomic under concurrency — inside the record's own save transaction (a rolled-back save rolls back the counter). The update path resolves the full matrix: a foreign-key reparent decrements the old parent and increments the new one; a condition flip (`if:` result changed) increments/decrements in place; a simultaneous reparent + flip composes both; a no-op save writes nothing. The previous condition state is reconstructed by transiently restoring the changed attributes to their pre-save values (`saved_changes`, `previous_changes` on 5.0). `recount_counter_caches!(association = nil)` repairs drift / backfills portably (no adapter-specific SQL: unconditional counters via `group(fk).count`, conditional via a Ruby tally), rewriting every parent. Macro-time `ArgumentError` validation: the `belongs_to` must be declared first, must not be polymorphic, the parent counter column must exist (deferred when the parent class isn't yet loadable — load-order tolerant), `:if` callable, `:touch` boolean, unknown options rejected. Zero new runtime dependencies.
- **Controllers::Cacheable**: HTTP conditional GET + declarative `Cache-Control` ("fresh_when/stale?-lite" for JSON APIs), with method names chosen NOT to shadow Rails' `ActionController::ConditionalGet`. `http_cache_actions :index, :show, max_age: 5.minutes, visibility: :public, must_revalidate:, no_store:, stale_while_revalidate:, vary:` declares a policy (repeatable; no actions = catch-all; LAST matching rule wins — the Deprecatable override convention) emitted via `after_action`; `no_store` overrides `max_age`, `Vary` is appended (deduped) to any existing header, and the policy rides a 304. `stale_resource?(resource, etag:, last_modified:)` sets the validators and, for a safe (GET/HEAD) request whose precondition matches, sends `304 Not Modified` and returns false (mirrors `stale?`); `set_cache_validators` / `request_matches_cache?` / overridable `cache_etag_for` / `cache_last_modified_for` round out the surface. Standards-correct: weak ETag `W/"<md5>"` from the resource's cache key (collections fold member keys + size), `Last-Modified` via `Time#httpdate` (not the hand-rolled-ISO8601 bug), `If-None-Match` weak comparison honouring `*` and lists, `If-Modified-Since` compared at whole-second granularity, and `If-None-Match` taking precedence over `If-Modified-Since` (RFC 7232 §3.3). Every `request`/`response` touch is guarded so it runs on bare objects. Macro-time `ArgumentError` validation for `:visibility`, durations, `:vary`, and the booleans. Zero new runtime dependencies.

## 1.19.0 (2026-06-13)

Two new concerns, selected by a unanimous three-judge design panel over six independently-proposed candidates (typed-JSON-settings and RFC-deprecation-headers each beat conditional counter caches, deep cloning, anonymization, params contracts, feature gates, and maintenance mode on value × shippability), then hardened in review (an `ActiveSupport::TimeWithZone` passed as `deprecated_at:`/`sunset_at:` — i.e. `Time.current` — was spuriously rejected as unparseable because `Module#===` ignores TimeWithZone's `is_a?(Time)` lie; a bare `Date` written to a `:datetime` key now anchors to midnight UTC instead of the host zone via `Date#to_time`; an unknown `header_format:` now raises at declaration time instead of silently emitting the RFC form). 894 examples, 0 failures.

### Added
- **Models::Storable**: typed, defaulted, optionally-validated accessors over a single JSON-or-text column ("store_attribute-lite") — native `store_accessor` is untyped on every supported Rails version (a form-submitted `"true"` stays a String), has no defaults and no per-key dirty methods. `storable_by :settings, theme: { type: :string, default: "light", in: %w[light dark] }, ...` (repeatable — same column merges keys, columns independent, subclasses add keys without mutating the parent; `prefix:`/`suffix:` affix the generated names) gives a casting reader/writer, a `?` predicate (boolean keys), `_changed?`/`_was` computed per key against the column's own previous value, and `reset_<key>` (key removal → default applies again, distinct from an explicitly-written nil, which reads back as nil). Casting via `ActiveModel::Type` with JSON-safe representations: `:decimal` as a precision-safe String, `:datetime` as UTC ISO8601 with microseconds, `:date` as ISO8601, `:json` passthrough (reader returns a dup — reassign, don't mutate). The codec never uses `serialize` (sidestepping the Rails 7.1 kwarg drift entirely): a plain text column is JSON-encoded/decoded manually and tolerantly (corrupt JSON → `{}`, garbage values cast to nil, readers never raise), while native `json`/`jsonb` columns and host-app-`serialize`d columns are detected lazily and handed the Hash. Undeclared keys are preserved; string keys throughout; `in:` adds an inclusion validation on the (affixed) accessor name, nil/absent passing. Every generated name is collision-checked against methods and columns at macro time; key specs are shape- and type-validated (`ArgumentError`, ColumnGuard for the column). Whole-column dirty / last-write-wins semantics documented. Zero new runtime dependencies.
- **Controllers::Deprecatable**: standards-based API endpoint deprecation — RFC 9745 `Deprecation` (final structured-fields form `@<unix>`, or the widely-deployed pre-RFC draft literal `true` via `header_format: :legacy`), RFC 8594 `Sunset` (IMF-fixdate via `Time#httpdate`, not the classic hand-rolled ISO8601 bug), and RFC 8288 `Link` rels (`rel="deprecation"` migration docs + `rel="successor-version"`, appended to any existing Link header, never clobbered). `deprecate_actions :index, :show, deprecated_at:, sunset_at:, link:, successor:, after_sunset:, header_format:, notify:` — repeatable, inherited; no positional actions = whole-controller catch-all; the LAST matching rule wins (deliberately the reverse of Idempotentable's first-match: deprecation rules are configuration overrides, so a base-controller catch-all is naturally overridden by a later action-specific declaration) and exactly one Deprecation header is ever emitted. Times parse eagerly at declaration (`ArgumentError` on garbage; bare dates = 00:00 UTC — sunset is an instant; `sunset_at >= deprecated_at` enforced; TimeWithZone accepted). `after_sunset: :gone` (requires `sunset_at`) halts with 410 `endpoint_sunset` at/after the boundary instant — headers still ride the 410 so the cut-off self-documents — via Respondable's `render_error` when present, inline envelope otherwise; the default `:headers` never blocks. Every matching hit instruments `deprecated_endpoint.concerns_on_rails` (`ActiveSupport::Notifications`) and `instance_exec`s `notify:` (raising notify propagates — broken metrics should be loud) through the `on_deprecated_access(rule)` override point, so teams can measure stragglers before flipping enforcement. `deprecation_active?`/`sunset_passed?` predicates for serializers; one UTC clock seam (`deprecation_now`). Zero new runtime dependencies.

## 1.18.0 (2026-06-12)

Two new concerns, designed and hardened through adversarial design- and code-review rounds (a shared-reflection registration strategy that produced invalid SQL was caught and replaced before implementation; a time-serialization path that silently lost sub-second precision likewise; a NULL page-boundary value that would have silently dropped rows now raises; a post-review pass fixed `has_many :through` aliasing, which crashed at macro time under lazy class loading and re-derived its `source:` from the alias name at query time). A follow-up enhancement round added bidirectional cursors, allow-listed order presets, and row-value predicates to CursorPaginatable, and `only:`/`except:`/`deprecated:`/`alias_foreign_key:` to Aliasable. 793 examples, 0 failures.

### Added
- **Models::Aliasable**: full association aliasing — `alias_association :writer, :author` (argument order mirrors `alias_method new, old`) gives read, write/assign, `build_`/`create_`/`create_!`/`reload_`/`reset_`, the `_ids` pair, and the query side (`joins`/`includes`/`preload`/`eager_load`/`where`-hash/`reflect_on_association`). One loaded cache under two names (`record.association(:alias)` IS the source's proxy) and only the source macro installs callbacks, so `dependent:`, counter caches, autosave and validations run exactly once. The query side registers a *renamed reflection copy* (registering the same object emits mismatched JOIN/WHERE table names — invalid SQL), with `class_name`/`foreign_key`/`foreign_type` (direct associations) or `source:` (`has_many`/`has_one :through` — resolved exactly when the through class is already loaded, anchored to the source association's own name when it is not) pinned so nothing re-derives from the alias name; the `_reflections` key form (String on <= 7.x, Symbol on newer) is probed at runtime. Aliases are inherited; re-declaring one with the same source in a subclass after redefining that source refreshes the reflection (descendant caches cleared), while repointing an existing alias at a different source raises. Collision validation sweeps every generated method name against associations, methods, columns, and virtual attributes — skipped gracefully when no database is reachable at load time. Aliases of aliases collapse to the terminal source; `has_and_belongs_to_many` is rejected (use `has_many :through`); the `belongs_to` FK attribute is not aliased by default (`alias_foreign_key: true` aliases the `<alias>_id`/`<alias>_type` pair via `alias_attribute`, collision-checked). Options: `only:`/`except:` narrow the generated method map by group (`:reader`/`:writer`/`:build`/`:reload`/`:ids`; narrowing re-declares prune their stale delegators); `deprecated:` (true or a String hint) warns through the new `ConcernsOnRails.deprecator` on every delegator call — the gradual-rename story. Zero new runtime dependencies.
- **Controllers::CursorPaginatable**: cursor/keyset pagination — the no-COUNT, concurrent-insert-stable complement to Paginatable. `cursor_paginate_by order: { created_at: :desc }, per_page: 25, max_per_page: 200` (+ per-call `order:`/`per_page:`); `cursor_paginated(scope)` returns the page (loaded Array, limit+1 has-more detection) and sets `X-Per-Page`, `X-Count` (this page — totals deliberately never computed), `X-Has-More`, `X-Next-Cursor`; `cursor_pagination_meta` memoizes for Respondable `meta:` composition. The primary key is always appended as a strict tiebreaker (duplicate values never skip/repeat rows; proven by a ties-walk spec) and the keyset WHERE is Arel OR-expansion, portable across adapters and mixed asc/desc. Cursors are opaque URL-safe Base64 tokens pinned to the table + column:direction list — malformed, tampered (non-scalar values, wrong arity), cross-model, or stale-config cursors raise `InvalidCursor`, auto-rescued to a 400 (`invalid_cursor`, `render_invalid_cursor` override point, delegates to Respondable) on any Rescuable controller. Boundary timestamps serialize at microsecond precision (`iso8601(6)`) and cast back through the model's attribute types so each adapter quotes natively. Ordering columns are chosen in code only, validated against the schema; `reorder` defeats `default_scope` ordering; composite/PK-less tables raise `ArgumentError`, as does a NULL ordering value on a page-boundary row (which would otherwise silently drop rows — SQL three-valued logic). Opt-in extras: `bidirectional: true` mints `X-Prev-Cursor`/`X-Has-Prev` (backward fetches walk the inverted ordering and flip back to canonical order; direction is pinned in the token, so prev tokens replayed at forward-only endpoints 400 and pre-bidirectional tokens stay valid forward cursors); `order_presets:`/`default_preset:`/`order_param:` give clients allow-listed named orderings (unknown names → 400 `invalid_order_preset`; switching presets mid-walk invalidates the cursor); `predicate: :auto` upgrades the keyset WHERE to a composite-index-friendly row-value tuple `(a, b, id) > (x, y, z)` on PostgreSQL/MySQL/SQLite under uniform directions, falling back to the portable OR-expansion (`:row` forces tuples and raises on mixed directions; `:or` forces the expansion). Zero new runtime dependencies (URL-safe Base64 via `pack("m0")`, as in WebhookVerifiable).

## 1.17.0 (2026-06-10)

Two new concerns, hardened by two adversarial review rounds (in-memory state is restored when a raising lock/unlock hook rolls the write back, so retries can't silently no-op; a hook aborting via `ActiveRecord::Rollback` makes `lock_access!`/`unlock_access!` return false instead of a fake success; invalid-UTF-8 signature headers fail closed instead of raising). 679 examples, 0 failures.

### Added
- **Models::Lockable**: failed-attempt tracking + account lockout ("Devise lockable-lite") for apps on Rails 8 native auth / `has_secure_password`. `lockable_by attempts: :failed_attempts, locked_at: :locked_at, max_attempts: 5, unlock_in: 15.minutes, prefix:/suffix:` — `register_failed_attempt!` increments SQL-side (`update_counters`: atomic under concurrency, NULL-coalescing) and auto-locks at the threshold; `access_locked?` / `lock_expired?` / `lock_expires_at` / `attempts_remaining` readers are side-effect free with lazy expiry (the boundary instant counts as unlocked); `lock_access!` / `unlock_access!` persist via `update_columns` (validations/callbacks bypassed so an invalid record can still be locked) with `before/after_lock`, `before/after_unlock` hooks in a transaction; `reset_failed_attempts!` is the hook-free successful-login path; expiry-aware `.locked` / `.unlocked` scopes (affixable, Ruby-computed cutoff so the SQL stays portable). An expired lock is cleared quietly on the next failed attempt — no unlock hooks fire from an attacker's guess. The attempts column is validated to be an integer column. Zero new runtime dependencies.
- **Controllers::WebhookVerifiable**: HMAC signature verification for inbound webhooks (Stripe/GitHub/Shopify and generic `:hex`/`:base64`). `verify_webhook *actions, secret:, scheme:, header:, tolerance:, digest:` appends rules (first match wins; no actions = catch-all); the `verify_webhook_signature!` before_action (public, skip-able) renders 401 (`webhook_signature_missing`/`webhook_signature_invalid`/`webhook_timestamp_stale`) or 400 (`webhook_signature_malformed`) and halts the action. Comparison is constant-time (digest-collapsed `secure_compare`, portable to Rails 5.0) and the attacker-controlled header is never decoded — garbage including invalid UTF-8 is scrubbed and fails closed instead of raising. Stripe: signs `"#{t}.#{body}"`, tries every `v1` (≤16), ignores unknown keys, first `t` feeds both the symmetric tolerance check (default 300s) and the payload so a re-stamped stale header stays dead. Secrets: String / callable (`instance_exec`'d per request, multi-tenant) / Array (rotation, any match passes); a secret resolving blank at request time raises `ArgumentError` (misconfiguration should page, not 401 into the provider's retry loop). `:shopify`/`:base64` encode via `pack("m0")` (no base64-gem dependency on Ruby 3.4). Delegates error bodies to `render_error` when Respondable is present. Zero new runtime dependencies.

## 1.16.0 (2026-06-10)

Two new concerns, hardened by an adversarial edge-case review. 574 examples, 0 failures.

### Added
- **Models::Auditable**: lightweight single-column change history ("paper_trail-lite"). `auditable_by :price, :status, into: :audit_log, actor: -> { Current.user&.email }, max_entries: 100` appends one JSON entry per changed field per save (creates record `from: nil`) into one text column — no extra tables, written in the same INSERT/UPDATE via `before_save`. Readers: `audit_trail`, `last_change_for(:field)`, `audited_changes_since(time)`, `clear_audit_trail!`. Tolerant JSON decode (corrupt column → `[]`), newest-N trimming (default 200), opt-in value truncation (`max_value_length:` stores the first N characters of long String values + `…`), values JSON-coerced (times → ISO8601 UTC, BigDecimal → precision-safe string, non-finite floats → `"NaN"`/`"Infinity"` strings), `"by"` omitted when no actor. Entries build on the persisted trail, so a save aborted by a later callback cannot duplicate entries on retry. Zero new runtime dependencies.
- **Controllers::Idempotentable**: Stripe-style `Idempotency-Key` support with an injectable store (`self.idempotency_store = Rails.cache`; contract: `#read`, `#write(expires_in:, unless_exist:)`, `#delete` — no in-process default on purpose). `idempotent_actions :create, ttl: 24.hours, lock_ttl: 1.minute, header: "Idempotency-Key", required: false` claims each key atomically, caches 2xx–4xx responses and replays them with `X-Idempotency-Replayed: true`; concurrent duplicates get 409 + `Retry-After`, payload mismatches get 422 (`idempotency_key_reuse`, fingerprint overridable), 5xx/exceptions release the claim so retries re-execute. Keys are validated (≤255 chars, control characters rejected to prevent response-header injection via the echoed `X-Idempotency-Key`), SHA256-hashed, and scoped per `controller#action`. Error bodies delegate to `render_error` when Respondable is present. Zero new runtime dependencies.

## 1.15.0 (2026-06-10)

A review-driven release: 23 correctness/safety fixes (each with a regression spec) and 7 backward-compatible enhancements. 510 examples, 0 failures.

### Fixed
- **Controllers::SecureHeadable**: `content_security_policy_for(report_only: true)` no longer silently drops the policy block — the policy is defined via `content_security_policy` and report-only mode is toggled separately (a report-only rollout previously registered no policy at all).
- **Controllers::Authorizable**: `require_role` / actor resolution now find a private or `helper_method` `current_user` (`respond_to?(.., true)`), so Devise-style private `current_user` is no longer denied.
- **Controllers::Sortable**: uses `reorder` so the requested sort replaces a model `default_scope` ORDER BY instead of becoming a silent secondary key.
- **Controllers::Paginatable**: the total count no longer breaks on grouped relations (it returned a Hash); it collapses to the group count.
- **Controllers::Filterable**: a nested-hash param in direct-where mode no longer raises a user-triggerable 500 — non-scalar values are ignored.
- **Controllers::Localizable**: the `Accept-Language` parser honors q-values (rejects `q=0`, orders by preference) per RFC 7231.
- **Controllers::ErrorHandleable**: the 404 handler renders a generic message instead of the raw `RecordNotFound` message, which leaked the model class name and queried attribute/value.
- **Models::SoftDeletable**: `deleted_within` uses an explicit `>=` predicate (the previous endless range was unsupported on Rails 5.x); `soft_delete_all` / `restore_all` roll the whole batch back when a record fails.
- **Models::Sluggable**: backfills a blank slug on save even when the source is unchanged, and no longer overwrites an explicitly-assigned slug.
- **Models::Publishable**: scopes branch on the column type so a boolean publishable column uses equality predicates instead of nonsensical timestamp comparisons.
- **Models::Hashable**: validates that `length` is positive; `:integer` drops dead padding code.
- **Models::Taggable**: `tagged_with` matches consistently (all branches use LIKE) and escapes the delimiter so a wildcard delimiter matches literally.
- **Models::Monetizable** / **Support::Money**: no spurious `-` for amounts that round to zero; `subunit_to_unit: 0` is rejected.
- **Models::Sequenceable**: the generation-time clock is memoized so a record's period anchor stays consistent (no boundary straddle).
- **gemspec**: `spec.metadata` is merged rather than reassigned, preserving the `license` key.

### Added
- **Models::Activatable** / **Models::Expirable**: `prefix:` / `suffix:` options to affix scope names, so `.active` / `.expired` can coexist with the same-named scopes from sibling concerns on one model.
- **Models::Publishable**: `before/after_publish` and `before/after_unpublish` lifecycle hooks.
- **Models::Stateable**: `before/after_transition` hooks fired by guarded `<event>!` transitions.
- **Models::Hashable**: `unique: true` retries on an in-Ruby collision before insert (parity with Tokenizable).
- **Controllers::Sortable**: applies multiple whitelisted columns from a comma-separated `params[:sort]`.
- **Controllers::Paginatable**: `pagination_meta(relation)` for body-based pagination (composes with `Respondable`'s `meta:`).

### Changed
- **Controllers::ErrorHandleable**: the default 404 message is now generic (`"Resource not found"`); override `handle_record_not_found` to surface detail in non-production environments.

### Docs
- Rewrote `CLAUDE.md` to cover all 29 concerns and 7 support modules, the model/controller layout, the macro conventions, the supported dependency ranges, and the release process.
- Noted native Rails 7.1+ alternatives (`normalizes`, `generates_token_for`) in `Normalizable` / `Tokenizable`.

## 1.14.1 (2026-06-07)

### Fixed
- **gemspec**: `source_code_uri` now points to the GitHub repository (`https://github.com/VSN2015/concerns_on_rails`) instead of the documentation site, so RubyGems' "Source Code" link resolves to the actual source again (it had been set to the Pages homepage in 1.14.0).

### Docs
- Added a GitHub Pages documentation site covering all 29 concerns (model + controller) — per-concern pages, search, and copyable examples.
- SPA: shared/deep links to in-page section anchors (e.g. `#api`, `#features`) now render the page instead of hanging on the loading placeholder.
- Landing page: corrected the `SoftDeletable` example to `#soft_delete!` / `#restore!` (instance `destroy` is a hard delete — only the class `destroy_all` soft-deletes), and replaced a non-existent `respond_*` reference with the real `render_success` / `render_error` helpers.
- Fixed two `Includable` doc examples that used an invalid controller constructor; added Open Graph / Twitter Card metadata for link previews.

## 1.14.0 (2026-06-06)

### Added
- **Controllers::Authorizable**: declarative, block-only per-action authorization gate. `authorize_by { current_user.admin? }` (arity-safe — also `|action|` / `|action, user|`) halts the first failing rule with 403; `require_role :admin, :editor, only: :publish` is sugar over the common role check. `only:` / `except:` scope a rule to a subset of actions. When `Respondable` is included the denial delegates to `render_error` (`code: "forbidden"`), otherwise the same envelope is rendered inline. Deliberately not a policy/ability framework (no policy objects, no ability DSL, no resource inference). Zero new runtime dependencies.
- **Controllers::Throttleable**: per-request rate limiting with a store-agnostic, injectable backend. `throttle_by limit: 100, period: 1.minute` (bucketed per-IP by default, or by any `by:` lambda) halts an over-limit request with 429 plus `Retry-After` and `X-RateLimit-Limit` / `X-RateLimit-Remaining` / `X-RateLimit-Reset`. Fixed-window counter keyed by a floored time bucket; requires an explicit atomic store (`self.throttleable_store = Rails.cache`) — there is no silent in-process default, so the first throttled request raises until one is configured. Backports the essentials of Rails 7.2's `rate_limit` (with standardized headers) to Rails 5.0+. Zero new runtime dependencies.
- **Controllers::Timezoneable**: per-request `Time.zone` selection via an `around_action` (`Time.use_zone`) — the time analogue of `Controllers::Localizable`. `timezoneable available: [...], default: "UTC"` resolves from `params` → `Time-Zone` header → cookie → default, every candidate validated through `ActiveSupport::TimeZone[...]` so it can never raise at request time; an unknown configured zone fails fast at declaration. Options `param:` / `header:` / `cookie:`. Zero new runtime dependencies.

### Notes
- All changes are additive and backward-compatible, with zero new runtime dependencies. The three new controller concerns stay namespace-only (`ConcernsOnRails::Controllers::*`), matching the existing controller concerns.

## 1.13.0 (2026-06-06)

### Added
- **Models::Maskable**: non-destructive display masking for sensitive attributes. `maskable :email, with: :email` adds a `masked_<field>` reader and never writes the column (the raw value stays in the DB). Presets `:email` / `:phone` / `:credit_card` / `:last4` / `:all`, a configurable `mask:` character, and a `Proc` escape hatch. Backed by `Support::Masker`; complements `Sanitizable`.
- **Models::Monetizable**: exact, float-free money handling over an integer subunit column. `monetizable :price_cents` derives `price` / `price=` / `formatted_price` (the `_cents` suffix is stripped, or name them with `as:`). Options `unit:` / `precision:` / `delimiter:` / `separator:` / `subunit_to_unit:`. Uses `BigDecimal` throughout; backed by `Support::Money`.
- **Controllers::Localizable**: per-request locale selection from `params` and/or the `Accept-Language` header via an `around_action` (`I18n.with_locale`). `localizable available: %i[en fr], default: :en`; options `param:` / `header:`. The resolved locale is always validated against `I18n.available_locales`, so it can never raise `I18n::InvalidLocale`.

### Notes
- All changes are additive and backward-compatible, with zero new runtime dependencies (BigDecimal and I18n already ship with the existing stack). `ConcernsOnRails::Maskable` / `ConcernsOnRails::Monetizable` are aliased to their `Models::*` modules; the controller concern stays namespace-only (`ConcernsOnRails::Controllers::Localizable`).

## 1.12.1 (2026-06-06)

### Added
- **Models::Sanitizable**: opt-in HTML sanitization for string attributes — defense-in-depth on top of Rails' default output escaping (not a replacement for it). `sanitizable :body, with: :safe_list` is **non-destructive by default** (`on: :read`): it adds a `sanitized_<field>` reader and leaves the stored column raw. `on: :write` is an explicit, lossy opt-in that overwrites the column in `before_validation` (so presence/length validations see the cleaned value). Presets: `:strip` (remove all tags), `:safe_list` (Rails' allow-list), `:no_links`, `:none`, plus custom `Array` / `Hash` (`{ tags:, attributes: }`) allow-lists and a `Proc` escape hatch. Schema-checked via `ColumnGuard`. Zero new runtime dependencies.
- **Controllers::SecureHeadable**: modern security response headers + a thin delegation to Rails' native Content-Security-Policy DSL. `secure_headers :nosniff, :sameorigin_frame, :no_referrer_leak, :no_cross_domain, :disable_legacy_xss` (and custom `"Header-Name" => "value"` pairs), applied in an `after_action`. `content_security_policy_for(report_only:, only:, except:, …, &block)` forwards straight to Rails. Ships `X-XSS-Protection: 0` (the only correct modern value) and deliberately does **not** scrub params. Zero new runtime dependencies.
- **Support::HtmlSanitizers**: shared, lazily-memoized, feature-detected (HTML5/HTML4) `FullSanitizer` / `SafeListSanitizer` / `LinkSanitizer` instances backing `Models::Sanitizable`, reusing the `rails-html-sanitizer` that already ships with Action View.

### Notes
- All changes are additive and backward-compatible. `ConcernsOnRails::Sanitizable` is aliased to `Models::Sanitizable`; the controller concern stays namespace-only (`ConcernsOnRails::Controllers::SecureHeadable`), matching the existing controller concerns.
- These features were first tagged as `1.12.0`, but that tag's CI lint failed before the RubyGems publish step, so it was never released. `1.12.1` is the first published version carrying them.

## 1.11.2 (2026-06-06)

### Added
- **Models::Taggable**: Lightweight, dependency-free tagging over a single string column (no join tables, no tagging engine; works on any database including SQLite). `taggable_by :tags` adds `tag_list` get/set (accepts a String or an Array, stripped + de-duped), `add_tags` / `remove_tags`, a `tagged_with?` predicate, a boundary-safe `tagged_with(*tags, any:)` class scope (AND by default, OR with `any: true`), and `all_tags`. Options: `delimiter:` and `downcase:`. Reach for `acts-as-taggable-on` when you need tag contexts, ownership, or tag clouds.
- **Models::SoftDeletable**: `soft_deletable_by` gained `default_scope:` (default `true`) to opt out of the deleted-hiding `default_scope`; new explicit `soft_delete_all` class method (preferred over the `destroy_all` override).
- **Models::Sluggable**: `sluggable_by` gained `reserved_words:` (reject slugs like `new` / `edit` / `admin` — saving such a record fails validation) and `finders: true` (`Model.find` accepts a slug directly), layering friendly_id's `:reserved` / `:finders` modules.
- **Models::Sortable**: `sortable_by` now threads acts_as_list's `scope:` (independent position sequence per group) and `add_new_at:` (`:top` / `:bottom`) options through to `acts_as_list`.

### Fixed
- **Models::SoftDeletable**: `soft_delete!` / `restore!` (and the bulk `soft_delete_all` / `restore_all` / `destroy_all`) now run inside a transaction, so a raising `before_*` / `after_*` hook rolls the timestamp change back instead of leaving a half-applied state — adopting `discard`'s transactional playbook.

### Notes
- All changes are backward-compatible: the soft-delete `default_scope` stays on by default and `destroy_all` continues to soft-delete. New models are encouraged to set `default_scope: false` and use the explicit `soft_delete_all`.

## 1.11.1 (2026-06-05)

### Added
- **Models::Addressable**: `addressable_by` gained four options:
  - `lengths:` — per-part length limits (`{ line1: 100, city: 3..50 }`); an Integer is a positive maximum, a Range is `min..max` (inclusive/exclusive, endless, and beginless all supported). Length is measured on the normalized value; messages mirror Rails (singular/plural). Bad bounds raise an `ArgumentError` at load time.
  - `allow_blank:` — per-field opt-out (an Array of parts, or `true`) for the length check when a value is blank. Independent of `required:`.
  - `normalize_country:` — opt-in canonicalization of a country value to its ISO 3166-1 alpha-2 code: a recognized English name (`"Canada"`) or 3-letter alpha-3 (`"CAN"`) maps to the alpha-2 (`"CA"`); unrecognized values are left untouched. Lets postal/state validation recognize a named country.
  - `if:` / `unless:` — standard Rails validation conditions (Symbol, Proc, or Array) gating the address validations. Normalization still runs unconditionally.

### Fixed
- **Models::Addressable**: a present-but-unrecognized country (e.g. a full name with `normalize_country` off, or an invalid code) no longer borrows the `default_country`'s postal/state rules. It now falls back to the permissive postal pattern and skips state validation, so valid foreign postal codes aren't rejected against the wrong country. `default_country` still applies when the country column is absent or blank.

### Internal
- **Support::AddressData**: added `COUNTRY_DATA` (all 249 ISO 3166-1 countries → `[name, alpha-3]`) as the single source of truth; `ISO_COUNTRY_CODES` and the name / alpha-3 lookups are derived from it, and a new `normalize_country_code` backs the country normalization.

## 1.10.0 (2026-06-03)

### Added
- **Models::Addressable**: Declarative postal-address normalization + format validation via a single `addressable_by` macro. Maps the canonical parts (`line1` / `line2` / `city` / `state` / `postal_code` / `country`) onto real columns — any subset works, missing columns are skipped, and required parts are schema-checked. Normalizes in `before_validation` (strip + squish, postal-code upcasing with canonical CA spacing, 2-letter country/state codes upcased) and validates required-part presence, ISO 3166-1 alpha-2 country codes, per-country postal formats (US/CA/GB/AU/DE/FR + a permissive fallback), and opt-in US/CA state codes. Offline and dependency-free; layer real deliverability checks via the opt-in `verify_with:` callable. Adds helpers `full_address`, `address_lines`, `address_present?`, `address_complete?`, and `address_attributes`.

### Internal
- Added `ConcernsOnRails::Support::AddressData` — ISO 3166-1 alpha-2 country codes, per-country postal-format patterns, US state / CA province sets, and the case-insensitive lookups (`valid_country?`, `postal_format_for`, `valid_state?`, `normalize_postal`) backing the Addressable concern.

## 1.9.0 (2026-05-25)

### Added
- **Models::Stateable**: Lightweight string-backed state machine — predicates (`draft?`, `published?`), scopes (`Article.draft`), direct setters (`published!`), guarded transitions (`publish!` / `may_publish?`) with optional `transitions:` config, generic `transition_to!`, and a configurable default applied via `after_initialize`. Supports `prefix:` / `suffix:` to avoid name clashes. Raises `Stateable::InvalidTransition` for disallowed state changes.
- **Controllers::Includable**: Whitelisted association sideloading + sparse fieldsets for JSON APIs. `includable :author, :comments, fields: { articles: %i[id title] }` declares an allow-list; `with_includes(relation)` applies only the requested, permitted associations; `requested_includes` / `requested_fields` return sanitized values to pass directly to serializers.
- **Models::SoftDeletable**: New scopes `with_deleted` (all records including deleted), `only_deleted` (alias for `soft_deleted`), `deleted_within(duration)` (recently deleted in a time window); new class method `restore_all` (bulk-restores all soft-deleted records).
- **Models::Publishable**: New scopes `scheduled` (future `published_at`) and `draft` (nil `published_at`); predicates `scheduled?` / `draft?`; mutator `publish_at!(time)` for scheduling a future publish; opt-in `publishable_by :published_at, default_scope: true` to hide unpublished records from `.all` (default is off).
- **Models::Searchable**: New options — `mode: :all` (AND all whitespace-separated terms across fields instead of OR), `match: :prefix` (anchors at start) / `match: :exact` (full match) / `match: :contains` (default, substring); option validation raises `ArgumentError` for unknown values.
- **Models::Sluggable**: New options — `history: true` (keeps slug history via the `friendly_id_slugs` table so old slugs still resolve) and `scope: :account_id` (slug uniqueness scoped to a foreign-key column). Both delegate to `friendly_id`'s built-in `:history` / `:scoped` modules.

### Internal
- Extracted duplicated column-existence checks from all 11 model concerns into `ConcernsOnRails::Support::ColumnGuard`. Error messages are now unified: `"<Concern>: '<field>' does not exist in the database (table: <table>)"` — the `/does not exist/` substring is preserved across all concerns.
- Extracted duplicated random-value generation (`Hashable` `:custom` branch + `Tokenizable`) into `ConcernsOnRails::Support::RandomValue`. No behavior change.

## 1.8.2 (2026-05-22)

### Internal
- Regenerated `Gemfile.lock` so the pinned `concerns_on_rails` version matches the gemspec. No behavior change.

### Notes
- The `v1.8.1` tag was pushed but failed CI (`bundle install --deployment` rejected the stale `Gemfile.lock`); `1.8.2` is the first usable release of the Tokenizable concern.

## 1.8.1 (2026-05-22)

### Internal
- Refactored `Models::Tokenizable` `class_methods` blocks to satisfy `Metrics/BlockLength`. No behavior change.

### Notes
- The `v1.8.0` tag was pushed but failed RuboCop; `1.8.1` is the first usable release of the Tokenizable concern.

## 1.8.0 (2026-05-22)

### Added
- **Models::Tokenizable**: Security-token generation for API keys, invite codes, share links, password-reset tokens. Each `tokenizable_by` call adds an independently-configured field (one model can hold many tokens). Defaults to 32-char URL-safe values; also supports `:hex`, `:alphanumeric`, and `:numeric` types with a configurable `length:`. Auto-generates on create with best-effort uniqueness retry, and provides `regenerate_<field>!`, `revoke_<field>!`, `<field>?`, and a timing-safe `.authenticate_by_<field>` class method.

## 1.7.0 (2026-05-21)

### Added
- **Models::Searchable**: LIKE-based search across one or more columns via `searchable_by :title, :body`. Adds a `.search(query)` scope that uses Arel's `matches` (emits `ILIKE` on Postgres, `LIKE` elsewhere), ORs predicates across all configured fields, escapes user input so `%` / `_` / `\` are treated as literals, and returns the full relation for blank queries.
- **Models::Activatable**: Boolean active/inactive toggle via `activatable_by` (defaults to the `:active` column). Adds `.active` / `.inactive` scopes (treats `NULL` as inactive), predicates (`active?`, `inactive?`), and mutators (`activate!`, `deactivate!`, `toggle_active!`).
- **Controllers::ErrorHandleable**: `rescue_from` handlers for `ActiveRecord::RecordNotFound` (404), `ActionController::ParameterMissing` (400), and `ActiveRecord::RecordInvalid` (422) that render the same JSON envelope as `Respondable#render_error`. Each handler is overridable for custom wording. Pairs naturally with `Respondable`.

## 1.6.0 (2026-05-19)

### Added
- **Models::Normalizable**: Declarative attribute normalization via `before_validation`. Supports built-in presets (`:email`, `:phone`, `:whitespace`, `:squish`, `:downcase`, `:upcase`) and custom lambdas. Works on Rails 5+ (no dependency on Rails 7.1's `normalizes`).
- **Controllers::Paginatable**: Offset-based pagination via `paginated(relation)` with `X-Total-Count` / `X-Page` / `X-Per-Page` / `X-Total-Pages` response headers. No Kaminari/will_paginate dependency.
- **Controllers::Filterable**: Declarative URL-param filtering via `filter_by` with three modes (direct `where`, named `scope:`, custom `with:` lambda). Pairs naturally with the model concerns (e.g., drive `Publishable.published` from a URL param).
- **Controllers::Sortable**: URL-param-driven ordering with a strict allow-list of sortable columns. Safe by default — non-whitelisted columns fall back to the configured default.
- **Controllers::Respondable**: Standardized JSON envelopes — `render_success(data:, status:, meta:)` and `render_error(message:, status:, code:, errors:)`.

### Changed
- Concerns are now organized under `ConcernsOnRails::Models::*` and `ConcernsOnRails::Controllers::*` namespaces. The pre-1.6 paths (`ConcernsOnRails::Sluggable`, etc.) continue to work as aliases — no migration is required.

## 1.5.0 (2026-05-16)

### Added
- Expirable: Single-timestamp expiry for tokens, API keys, sessions, and similar records. Adds `expirable_by` macro, `.active` / `.expired` / `.expiring_within(duration)` scopes, predicates (`active?`, `expired?`), mutators (`expire!`, `extend_expiry!`), and `time_until_expiry`. `nil` expiry means "never expires"; the expiry boundary is exclusive.

## 1.4.2 (2026-05-16)

### Added
- Schedulable: Manage time-windowed records via `starts_at` / `ends_at` columns. Adds `schedulable_by` macro, scopes (`.current`, `.upcoming`, `.expired`, `.active_at(time)`), predicates (`current?`, `upcoming?`, `expired?`, `active_at?`), and mutators (`start!`, `finish!`, `reschedule!`). Supports custom column names and open-ended schedules (`starts_at: nil`).

### Internal
- Refactored `active_at?` into two private predicate helpers (`schedulable_started_by?` / `schedulable_not_ended_at?`) to satisfy `Metrics/CyclomaticComplexity`.

### Notes
- The `v1.4.0` and `v1.4.1` tags were created but never released to RubyGems (CI failed on `Gemfile.lock` regeneration and a RuboCop complexity check respectively). `1.4.2` is the first usable release of the Schedulable concern.

## 1.3.0 (2026-05-16)

### Added
- Hashable: Auto-generate a random value on create (`:hex`, `:uuid`, `:integer`, or `:custom` alphabet). Adds `hashable_by` macro and a dynamic `regenerate_<field>!` instance method.

## 1.1.0 (2025-04-17)

### Added
- SoftDeletable: Add soft delete concern with configurable field, scopes, callbacks, and default_scope support

## 1.0.0 (2025-04-12)

### Added
- Initial release

### Fixed
- None