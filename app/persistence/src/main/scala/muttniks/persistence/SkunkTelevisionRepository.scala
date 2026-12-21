package muttniks.persistence

import cats.effect.{IO, Resource}
import muttniks.domain.Dashboard
import play.api.libs.json.*
import scala.concurrent.duration.*
import skunk.Session
import skunk.codec.all.*
import skunk.implicits.*

final case class ApiResult(status: Int, body: JsObject)

final class SkunkTelevisionRepository(
    api: Resource[IO, Session[IO]],
    reports: Resource[IO, Session[IO]],
    listener: Resource[IO, Session[IO]]
) {
  private val call = sql"SELECT public.tv_api($text, $text, $text, $text::jsonb)::text".query(text)

  def invoke(operation: String, tokenHash: String, installation: String, payload: JsObject): IO[ApiResult] =
    api.use { session =>
      session.unique(call)((operation, tokenHash, installation, Json.stringify(payload))).map { raw =>
        val result = Json.parse(raw)
        ApiResult((result \ "status").as[Int], (result \ "body").as[JsObject])
      }
    }

  def listenForDashboardChanges(refresh: IO[Unit]): IO[Unit] =
    listener.use { session =>
      session.channel(id"tv_dashboard_changed").listenR(64).use { messages =>
        // Refresh once after LISTEN to cover writes during initial render or reconnection.
        // Skunk delivers socket errors on the query queue, separate from notifications.
        val ping = IO.sleep(8.seconds) *> session.unique(sql"SELECT 1".query(int4))
        refresh *> IO.race(messages.evalMap(_ => refresh).compile.drain, ping.foreverM).void
      }
    }

  private val summary = sql"SELECT users, installations, events, shows, transcripts FROM public.tv_summary"
    .query(int8 *: int8 *: int8 *: int8 *: int8)
  private val popular = sql"""SELECT event_name, sum(event_count)::bigint AS n
                             FROM public.tv_daily_events WHERE day >= current_date - 13
                             GROUP BY event_name ORDER BY n DESC, event_name LIMIT 6""".query(text *: int8)

  def dashboard(query: ReportQuery): IO[Dashboard] =
    reports.use { session =>
      for {
        totals <- session.unique(summary)
        top <- session.execute(popular)
        result <- query.run(session)
      } yield {
        val (users, devices, events, shows, transcripts) = totals
        val counters = Seq("Users" -> users, "Installations" -> devices, "Events" -> events,
          "Shows" -> shows, "Transcripts" -> transcripts)
        val rows = result.map { value =>
          val fields = Json.parse(value).as[JsObject]
          query.columns.map(name => fields(name) match {
            case JsString(str) => str
            case other => Json.stringify(other)
          })
        }
        Dashboard(counters, top, query.columns, rows)
      }
    }
}
