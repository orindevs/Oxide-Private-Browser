// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

package org.oxide.browser

import android.content.Context
import java.security.MessageDigest
import java.security.SecureRandom

/**
 * BIP-39 mnemonic generation and validation for Oxide Sync (sync).
 * 24 words = 256-bit entropy + 8-bit SHA-256 checksum. Wordlist: assets/bip39/english.txt
 * (official BIP-39 English list, sha256 2f5eed53..). Flutter packs assets under flutter_assets/.
 */
object Bip39 {
    private const val WORDLIST_PATH = "flutter_assets/assets/bip39/english.txt"
    private var wordlist: List<String>? = null

    @Synchronized
    fun words(ctx: Context): List<String> {
        wordlist?.let { return it }
        val list = ctx.assets.open(WORDLIST_PATH).bufferedReader(Charsets.UTF_8).use { reader ->
            reader.readLines().map { it.trim() }.filter { it.isNotEmpty() }
        }
        require(list.size == 2048) { "bip39 wordlist has ${list.size} entries" }
        wordlist = list
        return list
    }

    fun generate(ctx: Context): List<String> {
        val entropy = ByteArray(32)
        SecureRandom().nextBytes(entropy)
        return try {
            encode(ctx, entropy)
        } finally {
            entropy.fill(0)
        }
    }

    fun encode(ctx: Context, entropy: ByteArray): List<String> = encodeWith(words(ctx), entropy)

    fun isValid(ctx: Context, input: List<String>): Boolean = isValidWith(words(ctx), input)

    /** Pure encoding with a given word list (32 bytes of entropy to 24 words). Used by the native checks. */
    internal fun encodeWith(wl: List<String>, entropy: ByteArray): List<String> {
        require(entropy.size == 32) { "256-bit entropy required" }
        val checksum = MessageDigest.getInstance("SHA-256").digest(entropy)
        try {
            val bits = StringBuilder(264)
            for (b in entropy) bits.append(String.format("%8s", Integer.toBinaryString(b.toInt() and 0xFF)).replace(' ', '0'))
            bits.append(String.format("%8s", Integer.toBinaryString(checksum[0].toInt() and 0xFF)).replace(' ', '0'))
            return (0 until 24).map { i -> wl[bits.substring(i * 11, i * 11 + 11).toInt(2)] }
        } finally {
            checksum.fill(0)
        }
    }

    /** Pure validation with a given word list. Trims and lower-cases the words first. */
    internal fun isValidWith(wl: List<String>, input: List<String>): Boolean {
        val normalized = input.map { it.trim().lowercase() }
        if (normalized.size != 24) return false
        val indexes = normalized.map { wl.indexOf(it) }
        if (indexes.any { it < 0 }) return false
        val bits = StringBuilder(264)
        for (v in indexes) bits.append(String.format("%11s", Integer.toBinaryString(v)).replace(' ', '0'))
        val entropy = ByteArray(32) { i -> bits.substring(i * 8, i * 8 + 8).toInt(2).toByte() }
        return try {
            encodeWith(wl, entropy) == normalized
        } finally {
            entropy.fill(0)
        }
    }
}
