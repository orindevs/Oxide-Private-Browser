package org.oxide.browser

// Round-trip checks for VaultTransfer (7.7), run on the JVM by tools/vault_transfer_check.sh.
fun main() {
    var failed = 0
    fun check(name: String, ok: Boolean) {
        println((if (ok) "PASS " else "FAIL ") + name)
        if (!ok) failed++
    }
    val plain = "site,username,password\nexample.com,alice,\"p,\"\"w\"\"\"\n"
    val blob = VaultTransfer.encrypt(plain, "correct horse")
    check("round trip returns the same text", VaultTransfer.decrypt(blob, "correct horse") == plain)
    check("wrong passphrase is rejected", VaultTransfer.decrypt(blob, "wrong horse!") == null)
    check("file has no plain text", !blob.contains("alice") && !blob.contains("example.com"))
    check("two exports differ (random salt and IV)", VaultTransfer.encrypt(plain, "correct horse") != blob)
    val tampered = blob.replace(Regex("\"data\":\"([0-9a-f]{2})"), "\"data\":\"00")
    check("tampered data is rejected", VaultTransfer.decrypt(tampered, "correct horse") == null)
    check("non-Oxide file is rejected", VaultTransfer.decrypt("{\"hello\":1}", "correct horse") == null)
    var short = false
    try { VaultTransfer.encrypt(plain, "short") } catch (e: IllegalArgumentException) { short = true }
    check("passphrase under 8 characters is refused", short)
    println(if (failed == 0) "ALL PASS" else "FAILED: $failed")
    if (failed > 0) kotlin.system.exitProcess(1)
}
