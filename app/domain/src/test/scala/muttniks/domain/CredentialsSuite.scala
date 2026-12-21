package muttniks.domain

import munit.FunSuite
import java.util.{Base64, UUID}
import java.nio.charset.StandardCharsets.UTF_8

final class CredentialsSuite extends FunSuite {
  test("one opaque token, one digest, no raw secret in the database argument") {
    val token = Credentials.generate()
    assertEquals(Base64.getUrlDecoder.decode(token).length, 32)
    assertNotEquals(Credentials.generate(), token)
    val digest = Credentials.digest(token)
    assert(digest.matches("[a-f0-9]{64}"))
    assertEquals(Credentials.tokenHash(Seq("Bearer " + token), issuing = false), Some(digest))
    assertEquals(Credentials.tokenHash(Seq("bearer " + token), issuing = true), Some(digest))
  }

  test("only first registration accepts a missing bearer, invalid credentials never downgrade to anonymous") {
    assertEquals(Credentials.tokenHash(Nil, issuing = true), Some(""))
    assertEquals(Credentials.tokenHash(Nil, issuing = false), None)
    val auth = s"Bearer ${Credentials.generate()}"
    for (headers <- Seq(Seq(auth, auth), Seq("Basic admin"), Seq("Bearer "), Seq(auth + " "))) {
      assertEquals(Credentials.tokenHash(headers, issuing = true), None)
      assertEquals(Credentials.tokenHash(headers, issuing = false), None)
    }
  }

  test("canonical installation UUIDs work with uppercase or lowercase Swift values") {
    val id = UUID.randomUUID.toString
    assert(Credentials.validID(id))
    assert(Credentials.validID(id.toUpperCase))
    assert(!Credentials.validID("1-2-3-4-5"))
    assert(!Credentials.validID("absent"))
  }

  test("only configured operator credentials unlock reports") {
    val secret = Credentials.generate()
    val header = "Basic " + Base64.getEncoder.encodeToString(s"admin:$secret".getBytes(UTF_8))
    assert(Credentials.isOperator(List(header), Some(secret)))
    assert(!Credentials.isOperator(List(header), None))
    assert(!Credentials.isOperator(List(header), Some("")))
    assert(!Credentials.isOperator(List(header), Some("wrong")))
    assert(!Credentials.isOperator(List(header, header), Some(secret)))
    assert(!Credentials.isOperator(List("Bearer " + secret), Some(secret)))
  }
}
