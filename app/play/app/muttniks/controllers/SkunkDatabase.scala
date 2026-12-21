package muttniks.controllers

import cats.effect.{IO, Resource}
import cats.effect.unsafe.IORuntime
import com.typesafe.config.Config
import muttniks.persistence.{SkunkChainSyncRepository, SkunkPetRepository, SkunkLikeRepository, SkunkTelevisionRepository}
import org.typelevel.otel4s.metrics.Meter
import org.typelevel.otel4s.trace.Tracer
import play.api.inject.ApplicationLifecycle
import scala.concurrent.ExecutionContext
import scala.concurrent.duration.*
import skunk.{RedactionStrategy, Session}

final class SkunkDatabase(config: Config):
  given runtime: IORuntime = IORuntime.global
  private given Tracer[IO] = Tracer.noop[IO]
  private given Meter[IO] = Meter.noop[IO]

  private lazy val pg = config.getConfig("muttniks.postgres")
  lazy val session: Resource[IO, Session[IO]] = Session.Builder[IO]
    .withHost(pg.getString("host"))
    .withPort(pg.getInt("port"))
    .withUserAndPassword(pg.getString("user"), pg.getString("password"))
    .withDatabase(pg.getString("database"))
    .single

  lazy val pets = SkunkPetRepository(session)
  lazy val likes = SkunkLikeRepository(session)
  def sync(chainId: Long, address: String) = SkunkChainSyncRepository(session, chainId, address)

  def television(lifecycle: ApplicationLifecycle)(using ExecutionContext): SkunkTelevisionRepository =
    val tv = config.getConfig("tv")
    require(tv.getString("api-user") != tv.getString("dashboard-user"),
      "The dashboard requires a separate read-only login")

    def connection(kind: String): Session.Builder[IO] =
      val user = tv.getString(s"$kind-user")
      val password = tv.getString(s"$kind-password")
      require(user.nonEmpty && password.nonEmpty, s"Missing $kind database credentials")
      val parameters = Session.DefaultConnectionParameters ++ Map(
        "statement_timeout" -> "10000",
        "default_transaction_read_only" -> (if kind == "dashboard" then "on" else "off")
      )
      Session.Builder[IO]
        .withHost(tv.getString("host"))
        .withPort(tv.getInt("port"))
        .withDatabase(tv.getString("database"))
        .withUserAndPassword(user, password)
        .withConnectionParameters(parameters)
        .withRedactionStrategy(RedactionStrategy.All)

    // Allocate each pool once per Play application and release both on stop or reload.
    def pool(kind: String, max: Int): Resource[IO, Session[IO]] =
      val allocation = connection(kind).pooled(max).allocated.unsafeToFuture()
      lifecycle.addStopHook(() => allocation.flatMap(_._2.unsafeToFuture()))
      Resource.eval(IO.fromFuture(IO.pure(allocation))).flatMap(_._1)

    // Skunk reads even while pooled sessions are idle. Use statement_timeout for queries
    // and a socket timeout only on the dedicated LISTEN connection with its heartbeat.
    val listener = connection("dashboard").withReadTimeout(15.seconds).single
    new SkunkTelevisionRepository(pool("api", 8), pool("dashboard", 2), listener)
