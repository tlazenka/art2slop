package muttniks.domain

import java.nio.charset.StandardCharsets.UTF_8
import java.security.{MessageDigest, SecureRandom}
import java.util.{Base64, HexFormat, UUID}
import scala.util.Try

object Credentials {
  private val random = new SecureRandom()
  private val bearer = "(?i:Bearer) ([A-Za-z0-9_-]{43})".r

  def generate(): String = {
    val bytes = new Array[Byte](32)
    random.nextBytes(bytes)
    Base64.getUrlEncoder.withoutPadding.encodeToString(bytes)
  }

  def digest(token: String): String =
    HexFormat.of.formatHex(MessageDigest.getInstance("SHA-256").digest(token.getBytes(UTF_8)))

  // No credentials can mean a first registration. A bad restore must never create a new account.
  def tokenHash(headers: Seq[String], issuing: Boolean): Option[String] = headers match {
    case Seq() if issuing => Some("")
    case Seq(bearer(token)) => Some(digest(token))
    case _ => None
  }

  def validID(input: String): Boolean =
    input.length == 36 && Try(UUID.fromString(input)).toOption.exists(_.toString.equalsIgnoreCase(input))

  def isOperator(headers: Seq[String], password: Option[String]): Boolean =
    password.filter(_.nonEmpty).exists { secret =>
      val expected = "Basic " + Base64.getEncoder.encodeToString(s"admin:$secret".getBytes(UTF_8))
      headers.size == 1 && MessageDigest.isEqual(expected.getBytes(UTF_8), headers.head.getBytes(UTF_8))
    }
}
