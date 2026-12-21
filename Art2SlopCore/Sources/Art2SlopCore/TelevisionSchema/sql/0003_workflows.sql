-- Persisted state machines with activation witnesses.
--
-- Definitions come from workflows/*.workflow.json through the generated
-- reference data. An instance's witness is (instance_id, incarnation,
-- revision, state). A transition is the insertion of a receipt that names the
-- revision it produces; statements/workflow_apply.sql inserts it only when the
-- caller's witness is still current and the event is legal, so a stale or
-- illegal request changes nothing (zero rows) instead of raising. The
-- triggers reject every other write path. See "Directions - State
-- Machines.md", "SQLite as a witness and authority store".

CREATE TABLE workflow_definition (
    kind          TEXT PRIMARY KEY NOT NULL CHECK (kind GLOB '[a-z]*' AND kind NOT GLOB '*[^a-z0-9_]*'),
    version       INTEGER NOT NULL CHECK (version >= 1),
    lifecycle     TEXT NOT NULL CHECK (lifecycle IN ('finite', 'cyclic')),
    concurrency   TEXT NOT NULL CHECK (concurrency IN ('single', 'per_subject', 'unbounded')),
    subject       TEXT NOT NULL CHECK (subject IN ('media', 'playlist', 'bedtime_schedule', 'none')),
    initial_state TEXT NOT NULL,
    CHECK (concurrency <> 'per_subject' OR subject <> 'none')
);

CREATE TABLE workflow_state (
    kind        TEXT NOT NULL REFERENCES workflow_definition (kind),
    state       TEXT NOT NULL CHECK (state GLOB '[a-z]*' AND state NOT GLOB '*[^a-z0-9_]*'),
    is_terminal INTEGER NOT NULL CHECK (is_terminal IN (0, 1)),
    PRIMARY KEY (kind, state)
);

CREATE TABLE workflow_transition (
    kind        TEXT NOT NULL,
    source      TEXT NOT NULL,
    event       TEXT NOT NULL CHECK (event GLOB '[a-z]*' AND event NOT GLOB '*[^a-z0-9_]*'),
    destination TEXT NOT NULL,
    PRIMARY KEY (kind, source, event),
    FOREIGN KEY (kind, source) REFERENCES workflow_state (kind, state),
    FOREIGN KEY (kind, destination) REFERENCES workflow_state (kind, state)
);

-- GA4 events a transition writes in the same transaction, in order.
CREATE TABLE workflow_transition_event (
    kind       TEXT NOT NULL,
    source     TEXT NOT NULL,
    event      TEXT NOT NULL,
    ordinal    INTEGER NOT NULL CHECK (ordinal >= 0),
    event_name TEXT NOT NULL REFERENCES ga_event_catalog (event_name),
    PRIMARY KEY (kind, source, event, ordinal),
    FOREIGN KEY (kind, source, event) REFERENCES workflow_transition (kind, source, event)
);

CREATE TABLE workflow_instance (
    instance_id  TEXT PRIMARY KEY NOT NULL CHECK (length(instance_id) = 36),
    kind         TEXT NOT NULL REFERENCES workflow_definition (kind),
    subject_id   TEXT CHECK (subject_id IS NULL OR length(subject_id) = 36),
    incarnation  TEXT NOT NULL CHECK (length(incarnation) = 36),
    state        TEXT NOT NULL,
    revision     INTEGER NOT NULL CHECK (typeof(revision) = 'integer' AND revision >= 0),
    context_json TEXT NOT NULL CHECK (json_valid(context_json) AND json_type(context_json) = 'object'),
    created_us   INTEGER NOT NULL CHECK (created_us >= 0),
    updated_us   INTEGER NOT NULL,
    FOREIGN KEY (kind, state) REFERENCES workflow_state (kind, state),
    CHECK (updated_us >= created_us)
);

CREATE INDEX workflow_instance_subject ON workflow_instance (kind, subject_id, state);

-- The concurrency policy's claims. A row exists while its instance is not in
-- a terminal state: scope_key is '*' for single, the subject for per_subject.
CREATE TABLE workflow_active_scope (
    kind        TEXT NOT NULL,
    scope_key   TEXT NOT NULL,
    instance_id TEXT NOT NULL UNIQUE REFERENCES workflow_instance (instance_id) ON DELETE CASCADE,
    PRIMARY KEY (kind, scope_key)
);

CREATE TABLE workflow_receipt (
    instance_id  TEXT NOT NULL REFERENCES workflow_instance (instance_id) ON DELETE CASCADE,
    revision     INTEGER NOT NULL CHECK (typeof(revision) = 'integer' AND revision > 0),
    source       TEXT NOT NULL,
    event        TEXT NOT NULL,
    destination  TEXT NOT NULL,
    context_json TEXT NOT NULL CHECK (json_valid(context_json) AND json_type(context_json) = 'object'),
    command_id   TEXT NOT NULL UNIQUE CHECK (length(command_id) = 36),
    occurred_us  INTEGER NOT NULL CHECK (occurred_us >= 0),
    PRIMARY KEY (instance_id, revision)
);

CREATE TRIGGER workflow_instance_starts_initial
BEFORE INSERT ON workflow_instance
WHEN NEW.revision <> 0
  OR NEW.state IS NOT (SELECT initial_state FROM workflow_definition WHERE kind = NEW.kind)
BEGIN
    SELECT RAISE(ABORT, 'a workflow instance starts in its initial state at revision 0');
END;

CREATE TRIGGER workflow_instance_matches_subject
BEFORE INSERT ON workflow_instance
WHEN ((SELECT subject FROM workflow_definition WHERE kind = NEW.kind) = 'none') <> (NEW.subject_id IS NULL)
BEGIN
    SELECT RAISE(ABORT, 'a workflow instance has a subject exactly when its definition declares one');
END;

-- A second active instance in the same scope fails the primary key.
CREATE TRIGGER workflow_instance_claims_scope
AFTER INSERT ON workflow_instance
WHEN (SELECT concurrency FROM workflow_definition WHERE kind = NEW.kind) <> 'unbounded'
BEGIN
    INSERT INTO workflow_active_scope (kind, scope_key, instance_id)
    VALUES (
        NEW.kind,
        CASE (SELECT concurrency FROM workflow_definition WHERE kind = NEW.kind)
            WHEN 'single' THEN '*'
            ELSE NEW.subject_id
        END,
        NEW.instance_id
    );
END;

CREATE TRIGGER workflow_receipt_is_legal
BEFORE INSERT ON workflow_receipt
WHEN NOT EXISTS (
    SELECT 1
    FROM workflow_instance AS instance
    JOIN workflow_transition AS edge
      ON edge.kind = instance.kind
     AND edge.source = instance.state
     AND edge.event = NEW.event
     AND edge.destination = NEW.destination
    WHERE instance.instance_id = NEW.instance_id
      AND instance.revision + 1 = NEW.revision
      AND instance.state = NEW.source
)
BEGIN
    SELECT RAISE(ABORT, 'workflow receipt does not follow the current activation and a declared transition');
END;

CREATE TRIGGER workflow_receipt_advances_instance
AFTER INSERT ON workflow_receipt
BEGIN
    UPDATE workflow_instance
    SET state = NEW.destination,
        revision = NEW.revision,
        context_json = NEW.context_json,
        updated_us = CASE WHEN NEW.occurred_us > updated_us THEN NEW.occurred_us ELSE updated_us END
    WHERE instance_id = NEW.instance_id;

    DELETE FROM workflow_active_scope
    WHERE instance_id = NEW.instance_id
      AND EXISTS (
          SELECT 1
          FROM workflow_instance AS instance
          JOIN workflow_state AS state ON state.kind = instance.kind AND state.state = NEW.destination
          WHERE instance.instance_id = NEW.instance_id AND state.is_terminal = 1
      );
END;

CREATE TRIGGER workflow_instance_changes_by_receipt
BEFORE UPDATE ON workflow_instance
WHEN NEW.instance_id IS NOT OLD.instance_id
  OR NEW.kind IS NOT OLD.kind
  OR NEW.subject_id IS NOT OLD.subject_id
  OR NEW.incarnation IS NOT OLD.incarnation
  OR NEW.created_us IS NOT OLD.created_us
  OR NOT EXISTS (
      SELECT 1 FROM workflow_receipt AS receipt
      WHERE receipt.instance_id = NEW.instance_id
        AND receipt.revision = NEW.revision
        AND receipt.revision = OLD.revision + 1
        AND receipt.source = OLD.state
        AND receipt.destination = NEW.state
        AND receipt.context_json = NEW.context_json
  )
BEGIN
    SELECT RAISE(ABORT, 'workflow_instance changes only through workflow_receipt');
END;

CREATE TRIGGER workflow_receipt_is_immutable
BEFORE UPDATE ON workflow_receipt
BEGIN
    SELECT RAISE(ABORT, 'workflow_receipt rows are history and cannot change');
END;
