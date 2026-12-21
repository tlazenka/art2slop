package muttniks.controllers

import play.api.*
import play.api.ApplicationLoader.Context
import play.api.db.{DBComponents, HikariCPComponents}
import play.api.db.evolutions.EvolutionsComponents
import play.api.routing.Router
import play.filters.HttpFiltersComponents

import scala.concurrent.Future

final class MuttniksApplicationLoader extends ApplicationLoader:
  override def load(context: Context): Application =
    LoggerConfigurator(context.environment.classLoader).foreach:
      _.configure(
        context.environment,
        context.initialConfiguration,
        Map.empty
      )

    new MuttniksComponents(context).application


final class MuttniksComponents(context: Context)
  extends BuiltInComponentsFromContext(context)
    with DBComponents
    with HikariCPComponents
    with EvolutionsComponents
    with HttpFiltersComponents
    with _root_.controllers.AssetsComponents:

  private val legacy = configuration.get[Boolean]("muttniks.legacy")

  private given scala.concurrent.ExecutionContext = executionContext

  lazy val database =
    new SkunkDatabase(configuration.underlying)

  lazy val likeEvaluator =
    new LikeEvaluator()

  lazy val healthController =
    new HealthController(controllerComponents)

  lazy val petController =
    new PetController(
      controllerComponents,
      database
    )

  lazy val ssrController =
    new SsrController(
      controllerComponents,
      database,
      configuration.underlying
    )

  lazy val likeController =
    new LikeController(
      controllerComponents,
      database,
      likeEvaluator
    )

  lazy val chainSync =
    new ChainSync(
      configuration,
      database
    )

  if legacy then
    applicationEvolutions
    chainSync.start()
    applicationLifecycle.addStopHook { () =>
      chainSync.stop()
      Future.successful(())
    }

  override lazy val router: Router =
    if legacy then
      new _root_.legacy.Routes(
        httpErrorHandler, ssrController, healthController, petController, likeController, assets
      )
    else
      val television = database.television(applicationLifecycle)
      new _root_.router.Routes(
        httpErrorHandler,
        healthController,
        new CloudController(controllerComponents, television),
        new DashboardController(controllerComponents, configuration, television, applicationLifecycle),
        assets
      )
