package muttniks.persistence

import java.util.Locale
import skunk.codec.all.*
import skunk.implicits.*

/** Compile a bounded SELECT over aggregate views. Only identifiers from the schema below
  * are emitted into SQL. Literal values go through Skunk parameters.
  */
final class ReportQuery private (
    val columns: List[String], view: String, event: Option[String], order: String, limit: Int
) {
  private val projection = columns.mkString(", ")
  private val prefix = sql"SELECT row_to_json(r)::text FROM (SELECT #$projection FROM public.#$view"
  def run(session: skunk.Session[cats.effect.IO]): cats.effect.IO[List[String]] = event match {
    case Some(name) =>
      val query = sql"$prefix WHERE event_name = $text #$order LIMIT $int4) r".query(text)
      session.execute(query)((name, limit))
    case None =>
      val query = sql"$prefix #$order LIMIT $int4) r".query(text)
      session.execute(query)(limit)
  }
}

object ReportQuery {
  val example = "SELECT day, event_name, event_count, users, installations\nFROM tv_daily_events\nORDER BY day DESC LIMIT 50"
  private val views = Map(
    "tv_daily_events" -> List("day", "event_name", "event_count", "users", "installations"),
    "tv_summary" -> List("users", "installations", "events", "shows", "transcripts")
  )

  private val select = (
    """select (\*|[a-z_]+(?: *, *[a-z_]+)*) from (?:public\.)?([a-z_]+)""" +
    """(?: where event_name *= *'([a-z][a-z0-9_]{0,39})')?""" +
    """(?: order by ([a-z_]+)(?: (asc|desc))?)?(?: limit ([0-9]{1,3}))?;?"""
  ).r

  def parse(input: String): Option[ReportQuery] = {
    if (input.length > 1000) return None
    input.trim.toLowerCase(Locale.ROOT).replaceAll("\\s+", " ") match {
      case select(fields, source, name, sort, direction, max) =>
        for {
          view <- views.keys.find(_ == source)
          allowed = views(view)
          requested = if (fields == "*") allowed else fields.split(",").toList.map(_.trim)
          if requested.distinct.size == requested.size && requested.forall(allowed.contains)
          if name == null || view == "tv_daily_events"
          if sort == null || allowed.contains(sort)
          size = Option(max).fold(100)(_.toInt)
          if size > 0 && size <= 200
        } yield {
          val order = allowed.find(_ == sort).fold("") { column =>
            "ORDER BY " + column + (if (direction == "desc") " DESC" else " ASC")
          }
          new ReportQuery(requested.map(field => allowed.find(_ == field).get), view, Option(name), order, size)
        }
      case _ => None
    }
  }
}
