#!/usr/bin/env python3
"""Check art2slop's SQL over its analytics log against the shared fixtures.

The queries for Wrapped, suggestions and feature prompts live in
  Art2SlopModules/Sources/Art2SlopWrapped/Resources/Wrapped/*.sql
and read the event table that LocalAnalytics creates
(Sources/LocalAnalytics/LocalAnalytics.swift). The fixtures in
  Art2SlopModules/Tests/Art2SlopWrappedTests/Fixtures
are also run by the Swift tests, so SQLite gives the same answers to both.

Checks:
  * each file is one read-only statement, using only the known parameters
    and no feature newer than SQLite 3.31;
  * Wrapped and suggestion queries share the same `event` base clause;
  * every fixture case returns exactly its expected rows, in order.
The queries run on a read-only connection, so a write would fail.
Needs only Python 3 and its sqlite3 module.
"""

from __future__ import annotations

import datetime
import json
import pathlib
import re
import sqlite3
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
QUERIES = ROOT / "Art2SlopModules" / "Sources" / "Art2SlopWrapped" / "Resources" / "Wrapped"
FIXTURES = ROOT / "Art2SlopModules" / "Tests" / "Art2SlopWrappedTests" / "Fixtures"
ANALYTICS = ROOT / "Sources" / "LocalAnalytics" / "LocalAnalytics.swift"

PARAMETERS = {"start", "end", "fallback_offset", "limit", "today"}
# Functions and syntax added after SQLite 3.31, which the queries avoid.
NEWER = [r"->", r"\bunixepoch\s*\(", r"\biif\s*\(", r"\bformat\s*\(", r"\bjson_each\b", r"\bRETURNING\b",
         r"\b(?:floor|ceil|ceiling|pow|power|sqrt|ln|log)\s*\("]
ALL_TIME_END = 4102444800.0  # 2100-01-01, as the Swift tests use for an open end.


def fail(message: str) -> None:
    raise SystemExit(f"television wrapped: {message}")


def analytics_schema() -> str:
    """The CREATE statements LocalAnalytics runs, plus the two columns it adds."""
    source = ANALYTICS.read_text()
    match = re.search(r'let schema = """\n(.*?)\n\s*"""', source, re.S)
    if not match or "CREATE TABLE IF NOT EXISTS analytics" not in match.group(1):
        fail(f"could not find the analytics schema in {ANALYTICS.relative_to(ROOT)}")
    columns = re.findall(r'for column in \[(.*?)\] where !columns.contains', source)
    if not columns:
        fail("could not find the columns LocalAnalytics adds to an existing table")
    added = [name.strip().strip('"') for name in columns[0].split(",")]
    return match.group(1) + "\n" + "\n".join(f"ALTER TABLE analytics ADD COLUMN {name} TEXT;" for name in added)


def base_clause(sql: str) -> str:
    match = re.search(r"WITH event AS \(\n(.*?)\n\)", sql, re.S)
    return match.group(1) if match else ""


def lint(queries: dict[str, str]) -> None:
    bases = {name: base_clause(sql) for name, sql in queries.items()}
    reference = bases.get("wrapped_summary", "")
    if not reference:
        fail("wrapped_summary.sql has no `WITH event AS (` base clause")
    for name, sql in queries.items():
        # Prompt rules also inspect events outside Wrapped's event set.
        if name not in {"feature_prompt", "sign_out_prompt"} and bases[name] != reference:
            fail(f"{name}.sql does not start with the same `event` base clause as wrapped_summary.sql")
        body = re.sub(r"--[^\n]*", "", sql)
        body = re.sub(r"'(?:[^']|'')*'", "''", body)
        unknown = set(re.findall(r"[:@$]([A-Za-z_][A-Za-z0-9_]*)", body)) - PARAMETERS
        if unknown:
            fail(f"{name}.sql uses unknown parameters {sorted(unknown)}")
        if "?" in body:
            fail(f"{name}.sql uses a positional parameter")
        for pattern in NEWER:
            if re.search(pattern, body, re.I):
                fail(f"{name}.sql uses {pattern!r}, which needs a SQLite newer than 3.31")
        if body.strip().rstrip(";").count(";"):
            fail(f"{name}.sql must hold exactly one statement")


def epoch(value) -> float | None:
    if value is None:
        return None
    local = datetime.datetime.strptime(value["at"], "%Y-%m-%d %H:%M:%S").replace(tzinfo=datetime.timezone.utc)
    return local.timestamp() - value["offset"]


def expected_value(value):
    if isinstance(value, dict) and set(value) == {"at", "offset"}:
        return epoch(value)
    return value


def same(actual, expected) -> bool:
    if isinstance(expected, (int, float)) and not isinstance(expected, bool) \
            and isinstance(actual, (int, float)) and not isinstance(actual, bool):
        return abs(actual - expected) < 1e-6
    return actual == expected and type(actual) is type(expected)


def build_database(path: pathlib.Path, events: list[dict]) -> None:
    connection = sqlite3.connect(path)
    connection.executescript(analytics_schema())
    for event in events:
        local = datetime.datetime.strptime(event["local"], "%Y-%m-%d %H:%M:%S").replace(tzinfo=datetime.timezone.utc)
        occurred_at = local.timestamp() - event["utc_offset"]
        parameters = dict(event["parameters"])
        if event.get("record_offset", True):
            parameters["utc_offset"] = event["utc_offset"]
        connection.execute(
            "INSERT INTO analytics(occurred_at, event, properties, user_id, session_id) VALUES (?, ?, ?, '', 'fixture')",
            (occurred_at, event["name"], json.dumps(parameters, ensure_ascii=False)),
        )
    connection.commit()
    connection.close()


def run_case(connection: sqlite3.Connection, queries: dict[str, str], case: dict) -> int:
    parameters = {
        "start": epoch(case["start"]) if case["start"] else 0.0,
        "end": epoch(case["end"]) if case["end"] else ALL_TIME_END,
        "fallback_offset": case["fallback_offset"],
        "today": case["today"],
        "limit": case["limit"],
    }
    checked = 0
    for name, expected_rows in case["expected"].items():
        if name not in queries:
            fail(f"case {case['name']!r} expects unknown query {name}")
        cursor = connection.execute(queries[name], parameters)
        columns = [column[0] for column in cursor.description]
        rows = [dict(zip(columns, row)) for row in cursor.fetchall()]
        if len(rows) != len(expected_rows):
            fail(f"{case['name']} / {name}: {len(rows)} rows, expected {len(expected_rows)}:\n  {rows}")
        for index, (row, expected) in enumerate(zip(rows, expected_rows)):
            if set(row) != set(expected):
                fail(f"{case['name']} / {name} row {index}: columns {sorted(row)}, expected {sorted(expected)}")
            for column, value in expected.items():
                if not same(row[column], expected_value(value)):
                    fail(f"{case['name']} / {name} row {index} {column}: {row[column]!r}, "
                         f"expected {expected_value(value)!r}\n  {row}")
        checked += 1
    return checked


def main() -> int:
    queries = {path.stem: path.read_text() for path in sorted(QUERIES.glob("*.sql"))}
    if not queries:
        fail(f"no queries in {QUERIES.relative_to(ROOT)}")
    lint(queries)
    fixtures = sorted(FIXTURES.glob("*.json"))
    if not fixtures:
        fail(f"no fixtures in {FIXTURES.relative_to(ROOT)}")
    cases = checks = 0
    covered: set[str] = set()
    with tempfile.TemporaryDirectory() as directory:
        for fixture_path in fixtures:
            fixture = json.loads(fixture_path.read_text())
            database = pathlib.Path(directory) / (fixture_path.stem + ".sqlite")
            build_database(database, fixture["events"])
            connection = sqlite3.connect(f"file:{database}?mode=ro", uri=True)
            try:
                for case in fixture["cases"]:
                    checks += run_case(connection, queries, case)
                    covered.update(case["expected"])
                    cases += 1
            finally:
                connection.close()
    untested = sorted(set(queries) - covered)
    if untested:
        fail(f"no fixture checks {untested}")
    print(f"television wrapped: {len(queries)} queries, {cases} cases, {checks} result sets ok "
          f"(SQLite {sqlite3.sqlite_version})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
