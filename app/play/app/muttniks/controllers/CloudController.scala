package muttniks.controllers

import cats.effect.unsafe.implicits.global
import muttniks.domain.Credentials
import muttniks.persistence.SkunkTelevisionRepository
import play.api.libs.json.*
import play.api.mvc.*
import scala.concurrent.{ExecutionContext, Future}
import scala.util.control.NonFatal
import skunk.exception.PostgresErrorException

final class CloudController(
    cc: ControllerComponents,
    postgres: SkunkTelevisionRepository
)(using ec: ExecutionContext) extends AbstractController(cc) {
  def issue = endpoint("issue")
  def profile = endpoint("profile")
  def events = endpoint("events")
  def media = endpoint("media")
  def transcript = endpoint("transcript")
  def recommendations = endpoint("recommendations")
  def signout = endpoint("signout")

  private def response(code: Int, body: JsObject): Result =
    Status(code)(body).withHeaders("Cache-Control" -> "no-store")

  private val unauthorized = response(401, Json.obj("error" -> "unauthorized"))
    .withHeaders("WWW-Authenticate" -> "Bearer")
  private val invalid = response(400, Json.obj("error" -> "invalid_request"))

  private def endpoint(operation: String): Action[JsValue] = Action.async(parse.json(4L * 1024 * 1024)) { request =>
    val issuing = operation == "issue"
    val hash = Credentials.tokenHash(request.headers.getAll("Authorization"), issuing)
    val installation = request.headers.getAll("X-Installation-ID")
    val body = request.body.asOpt[JsObject]

    (hash, installation, body) match {
      case (None, _, _) => Future.successful(unauthorized)
      case (Some(bearerHash), Seq(id), Some(input)) if Credentials.validID(id) &&
          (!issuing || (input \ "localUserID").asOpt[String].exists(Credentials.validID)) =>
        val token = Option.when(issuing)(Credentials.generate())
        val payload = token match {
          case Some(secret) => Json.obj("localUserID" -> input("localUserID"),
            "newTokenHash" -> Credentials.digest(secret))
          case None => input - "newTokenHash"
        }
        postgres.invoke(operation, bearerHash, id, payload).unsafeToFuture().map { reply =>
          if (reply.status == 401) unauthorized
          else {
            val output = token.filter(_ => reply.status / 100 == 2)
              .fold(reply.body)(secret => reply.body + ("accessToken" -> JsString(secret)))
            response(reply.status, output)
          }
        }.recover {
          case e: PostgresErrorException if e.code.startsWith("22") || e.code.startsWith("23") => invalid
          case NonFatal(_) => response(503, Json.obj("error" -> "service_unavailable"))
        }
      case _ => Future.successful(invalid)
    }
  }
}
