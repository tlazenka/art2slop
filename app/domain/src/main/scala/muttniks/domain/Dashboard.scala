package muttniks.domain

final case class Dashboard(summary: Seq[(String, Long)], popular: List[(String, Long)],
                           columns: List[String], rows: List[List[String]])
