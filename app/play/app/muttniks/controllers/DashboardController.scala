package muttniks.controllers

import cats.effect.unsafe.implicits.global
import muttniks.domain.Credentials
import muttniks.persistence.{ReportQuery, SkunkTelevisionRepository}
import play.api.Configuration
import play.api.inject.ApplicationLifecycle
import play.api.mvc.*
import scala.concurrent.{ExecutionContext, Future}
import scala.util.control.NonFatal

final class DashboardController(
    cc: ControllerComponents,
    config: Configuration,
    postgres: SkunkTelevisionRepository,
    lifecycle: ApplicationLifecycle
)(using ec: ExecutionContext) extends AbstractController(cc) {
  private val password = config.getOptional[String]("tv.operator-password")
  private lazy val live = new DashboardChanges(postgres, lifecycle)

  def index: Action[AnyContent] = Action.async { implicit request => renderReport(ReportQuery.example) }

  def query: Action[Map[String, Seq[String]]] = Action.async(parse.formUrlEncoded(8192)) { implicit request =>
    renderReport(request.body.get("sql").flatMap(_.headOption).getOrElse(""))
  }

  def changes: Action[AnyContent] = Action.async { implicit request =>
    authorized {
      Future.successful(Ok.chunked(live.events).as("text/event-stream").withHeaders("X-Accel-Buffering" -> "no"))
    }
  }

  private def authorized(run: => Future[Result])(implicit request: RequestHeader): Future[Result] = {
    val response = if (!Credentials.isOperator(request.headers.getAll("Authorization"), password)) {
      Future.successful(Unauthorized.withHeaders("WWW-Authenticate" -> "Basic realm=\"art2slop\""))
    } else run
    response.map(_.withHeaders("Cache-Control" -> "no-store"))
  }

  private def renderReport(input: String)(implicit request: RequestHeader): Future[Result] =
    authorized {
      val parsed = ReportQuery.parse(input)
      // Keep the dashboard usable after a rejected query. Never submit rejected text to Postgres.
      postgres.dashboard(parsed.getOrElse(ReportQuery.parse(ReportQuery.example).get)).unsafeToFuture().map { dashboard =>
        val html = views.html.dashboard(dashboard, input, parsed.isDefined)
        if (parsed.isDefined) Ok(html) else BadRequest(html)
      }.recover { case NonFatal(_) => ServiceUnavailable("The reporting database is unavailable.") }
    }
}
