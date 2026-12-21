package muttniks.controllers

import cats.effect.IO
import cats.effect.unsafe.implicits.global
import muttniks.persistence.SkunkTelevisionRepository
import org.apache.pekko.NotUsed
import org.apache.pekko.stream.BoundedSourceQueue
import org.apache.pekko.stream.scaladsl.Source
import play.api.Logger
import play.api.inject.ApplicationLifecycle
import scala.concurrent.ExecutionContext
import scala.concurrent.duration.*

/** One application-wide listener. A slow tab needs at most one pending invalidation. */
private[controllers] final class DashboardChanges(
    postgres: SkunkTelevisionRepository,
    lifecycle: ApplicationLifecycle
)(using ExecutionContext) {
  private val logger = Logger(getClass)
  private val refresh = "data: refresh\n\n"
  private var clients = Set.empty[BoundedSourceQueue[String]]
  private var listening = false

  def events: Source[String, NotUsed] =
    Source.queue[String](1).watchTermination() { (queue, done) =>
      synchronized {
        clients += queue
        if (listening) queue.offer(refresh)
      }
      done.onComplete(_ => synchronized { clients -= queue })
      NotUsed
    }.keepAlive(15.seconds, () => ": keep-alive\n\n")

  private val broadcast = IO {
    synchronized {
      listening = true
      clients.foreach(_.offer(refresh))
    }
  }

  // Ending the response makes EventSource reconnect and request a fresh snapshot.
  private val disconnect = IO {
    synchronized {
      listening = false
      clients.foreach(_.complete())
      clients = Set.empty
    }
  }

  private val cancel = (postgres.listenForDashboardChanges(broadcast)
    .guarantee(disconnect)
    .handleErrorWith(_ => IO(logger.warn("Dashboard listener disconnected. Retrying in two seconds.")))
    *> IO.sleep(2.seconds)).foreverM.unsafeRunCancelable()
  lifecycle.addStopHook(cancel)
}
