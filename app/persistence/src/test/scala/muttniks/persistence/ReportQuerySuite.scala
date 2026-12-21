package muttniks.persistence

import munit.FunSuite

final class ReportQuerySuite extends FunSuite {
  test("query window supports projection, filters, ordering and limits on the aggregate views") {
    assert(ReportQuery.parse(ReportQuery.example).isDefined)
    assertEquals(ReportQuery.parse("SELECT * FROM tv_summary;").map(_.columns.size), Some(5))
    assertEquals(ReportQuery.parse(
      "SELECT users, day FROM public.tv_daily_events WHERE event_name = 'play_pause' ORDER BY day DESC LIMIT 200"
    ).map(_.columns), Some(List("users", "day")))
  }

  test("non-aggregate data, multiple statements, unsupported expressions and oversized input are rejected") {
    List(
      "SELECT * FROM pg_catalog.pg_class",
      "SELECT * FROM tv_summary; SELECT * FROM tv_summary",
      "SELECT token_hash FROM tv_summary",
      "SELECT users,users FROM tv_summary",
      "SELECT * FROM tv_summary ORDER BY day",
      "SELECT * FROM tv_daily_events LIMIT 201",
      "SELECT * FROM tv_daily_events LIMIT 0",
      "SELECT now() FROM tv_summary",
      "SELECT * FROM tv_summary WHERE event_name='play_pause'",
      "DELETE FROM tv_summary",
      "SELECT * FROM tv_summary" + " " * 1000
    ).foreach(query => assertEquals(ReportQuery.parse(query), None))
  }
}
