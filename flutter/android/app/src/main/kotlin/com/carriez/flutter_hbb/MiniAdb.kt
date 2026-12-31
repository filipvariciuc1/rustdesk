package com.carriez.flutter_hbb

// A tiny ADB client over TCP (adbd on port 5555), just enough to push the
// scrcpy server, run it, and open its sockets. Fork-only (devices tab on the
// phone). No library: the app pins kotlin-stdlib, so keep this plain.
//
// Protocol: 24-byte little-endian header (command, arg0, arg1, length,
// checksum, magic) + payload. One TCP connection carries many streams; each
// WRTE we send must be OKAYed before the next one on that stream.

import android.util.Base64
import android.util.Log
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.math.BigInteger
import java.net.InetSocketAddress
import java.net.Socket
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.security.KeyFactory
import java.security.KeyPairGenerator
import java.security.interfaces.RSAPrivateCrtKey
import java.security.spec.PKCS8EncodedKeySpec
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

private const val TAG = "MiniAdb"

private const val A_CNXN = 0x4e584e43
private const val A_AUTH = 0x48545541
private const val A_OPEN = 0x4e45504f
private const val A_OKAY = 0x59414b4f
private const val A_CLSE = 0x45534c43
private const val A_WRTE = 0x45545257
private const val A_STLS = 0x534c5453

private const val AUTH_TOKEN = 1
private const val AUTH_SIGNATURE = 2
private const val AUTH_RSAPUBLICKEY = 3

/** The RSA key adbd knows us by. Saved as PKCS#8 PEM, like adb's own `adbkey`. */
class AdbKey(private val key: RSAPrivateCrtKey) {
    private val n: BigInteger get() = key.modulus
    private val byteLen: Int get() = (n.bitLength() + 7) / 8

    /** PKCS#1 v1.5 signature of the 20-byte token, as adbd checks it (SHA-1 DigestInfo). */
    fun sign(token: ByteArray): ByteArray {
        val prefix = byteArrayOf(
            0x30, 0x21, 0x30, 0x09, 0x06, 0x05, 0x2b, 0x0e, 0x03, 0x02, 0x1a, 0x05, 0x00, 0x04, 0x14
        )
        val m = ByteArray(byteLen)
        val tLen = prefix.size + token.size
        m[0] = 0
        m[1] = 1
        for (i in 2 until byteLen - tLen - 1) m[i] = 0xff.toByte()
        m[byteLen - tLen - 1] = 0
        System.arraycopy(prefix, 0, m, byteLen - tLen, prefix.size)
        System.arraycopy(token, 0, m, byteLen - token.size, token.size)
        val s = BigInteger(1, m).modPow(key.privateExponent, n).toByteArray()
        val out = ByteArray(byteLen)
        val from = if (s.size > byteLen) s.size - byteLen else 0
        System.arraycopy(s, from, out, byteLen - (s.size - from), s.size - from)
        return out
    }

    /** adb's public key format: base64(RSAPublicKey struct) + " name" + NUL. */
    fun publicKeyBlob(name: String): ByteArray {
        val words = byteLen / 4
        val b = ByteBuffer.allocate(4 + 4 + words * 4 * 2 + 4).order(ByteOrder.LITTLE_ENDIAN)
        val r32 = BigInteger.ONE.shiftLeft(32)
        val n0inv = n.mod(r32).modInverse(r32).negate().mod(r32)
        val rr = BigInteger.ONE.shiftLeft(words * 32 * 2).mod(n)
        b.putInt(words)
        b.putInt(n0inv.toInt())
        putWords(b, n, words)
        putWords(b, rr, words)
        b.putInt(key.publicExponent.toInt())
        val text = Base64.encodeToString(b.array(), Base64.NO_WRAP) + " " + name
        return (text + "\u0000").toByteArray()
    }

    private fun putWords(b: ByteBuffer, v: BigInteger, words: Int) {
        var x = v
        val mask = BigInteger.valueOf(0xffffffffL)
        for (i in 0 until words) {
            b.putInt(x.and(mask).toLong().toInt())
            x = x.shiftRight(32)
        }
    }

    companion object {
        /** Loads `files/adbkey`, or makes and saves a new one. */
        fun loadOrCreate(dir: File): AdbKey {
            val f = File(dir, "adbkey")
            if (f.exists()) {
                try {
                    val pem = f.readText()
                        .replace(Regex("-----[A-Z ]+-----"), "")
                        .replace(Regex("\\s"), "")
                    val der = Base64.decode(pem, Base64.DEFAULT)
                    val k = KeyFactory.getInstance("RSA")
                        .generatePrivate(PKCS8EncodedKeySpec(der))
                    if (k is RSAPrivateCrtKey) return AdbKey(k)
                } catch (e: Exception) {
                    Log.e(TAG, "adbkey unreadable, making a new one: $e")
                }
            }
            val g = KeyPairGenerator.getInstance("RSA")
            g.initialize(2048)
            val kp = g.generateKeyPair()
            val b64 = Base64.encodeToString(kp.private.encoded, Base64.DEFAULT)
            f.writeText("-----BEGIN PRIVATE KEY-----\n$b64-----END PRIVATE KEY-----\n")
            return AdbKey(kp.private as RSAPrivateCrtKey)
        }
    }
}

class AdbStream internal constructor(
    private val adb: MiniAdb,
    val localId: Int,
    private val keepData: Boolean
) {
    @Volatile var remoteId = 0
    @Volatile var closed = false
    internal val opened = LinkedBlockingQueue<Boolean>(1)
    internal val acks = LinkedBlockingQueue<Boolean>()
    private val data = LinkedBlockingQueue<ByteArray>()
    private val eof = ByteArray(0)

    internal fun onData(b: ByteArray) {
        if (keepData) data.put(b)
    }

    internal fun onClose() {
        closed = true
        opened.offer(false)
        acks.offer(false)
        data.put(eof)
    }

    fun write(b: ByteArray, off: Int = 0, len: Int = b.size) {
        var o = off
        val end = off + len
        while (o < end) {
            if (closed) throw IOException("stream closed")
            val n = minOf(end - o, adb.maxPayload)
            adb.send(A_WRTE, localId, remoteId, b.copyOfRange(o, o + n))
            if (acks.poll(10, TimeUnit.SECONDS) != true) throw IOException("no ack")
            o += n
        }
    }

    fun close() {
        if (!closed) {
            closed = true
            try { adb.send(A_CLSE, localId, remoteId, null) } catch (_: Exception) {}
        }
        adb.forget(localId)
    }

    val input: InputStream = object : InputStream() {
        private var cur: ByteArray? = null
        private var pos = 0

        private fun fill(): Boolean {
            while (cur == null || pos >= cur!!.size) {
                val b = data.take()
                if (b === eof) {
                    data.put(eof)
                    return false
                }
                cur = b
                pos = 0
            }
            return true
        }

        override fun read(): Int = if (!fill()) -1 else (cur!![pos++].toInt() and 0xff)

        override fun read(b: ByteArray, off: Int, len: Int): Int {
            if (len == 0) return 0
            if (!fill()) return -1
            val n = minOf(len, cur!!.size - pos)
            System.arraycopy(cur!!, pos, b, off, n)
            pos += n
            return n
        }
    }
}

class MiniAdb private constructor(private val sock: Socket) {
    private val ins: InputStream = sock.getInputStream()
    private val outs: OutputStream = sock.getOutputStream()
    private val streams = ConcurrentHashMap<Int, AdbStream>()
    private val nextId = AtomicInteger(1)
    @Volatile var maxPayload = 4096
    @Volatile private var dead = false

    internal fun send(cmd: Int, a0: Int, a1: Int, payload: ByteArray?) {
        val len = payload?.size ?: 0
        var sum = 0
        if (payload != null) for (x in payload) sum += (x.toInt() and 0xff)
        val h = ByteBuffer.allocate(24).order(ByteOrder.LITTLE_ENDIAN)
        h.putInt(cmd).putInt(a0).putInt(a1).putInt(len).putInt(sum).putInt(cmd.inv())
        synchronized(outs) {
            outs.write(h.array())
            if (payload != null) outs.write(payload)
            outs.flush()
        }
    }

    private class Msg(val cmd: Int, val a0: Int, val a1: Int, val data: ByteArray)

    private fun readFully(b: ByteArray) {
        var o = 0
        while (o < b.size) {
            val n = ins.read(b, o, b.size - o)
            if (n < 0) throw IOException("connection closed")
            o += n
        }
    }

    private fun recv(): Msg {
        val h = ByteArray(24)
        readFully(h)
        val bb = ByteBuffer.wrap(h).order(ByteOrder.LITTLE_ENDIAN)
        val cmd = bb.int
        val a0 = bb.int
        val a1 = bb.int
        val len = bb.int
        if (len < 0 || len > 16 * 1024 * 1024) throw IOException("bad packet")
        val d = ByteArray(len)
        readFully(d)
        return Msg(cmd, a0, a1, d)
    }

    private fun handshake(key: AdbKey, status: (String) -> Unit) {
        send(A_CNXN, 0x01000001, 256 * 1024, "host::\u0000".toByteArray())
        var signed = false
        var sentKey = false
        while (true) {
            val m = recv()
            when (m.cmd) {
                A_CNXN -> {
                    maxPayload = minOf(m.a1, 256 * 1024).coerceAtLeast(4096)
                    return
                }
                A_STLS -> throw IOException("This device wants a TLS pairing")
                A_AUTH -> {
                    if (m.a0 != AUTH_TOKEN) continue
                    if (!signed) {
                        signed = true
                        send(A_AUTH, AUTH_SIGNATURE, 0, key.sign(m.data))
                    } else if (!sentKey) {
                        sentKey = true
                        status("Tap Allow on the other screen")
                        send(A_AUTH, AUTH_RSAPUBLICKEY, 0, key.publicKeyBlob("rustdesk-phone"))
                        sock.soTimeout = 60_000
                    } else {
                        throw IOException("Not allowed")
                    }
                }
            }
        }
    }

    private fun loop() {
        try {
            while (!dead) {
                val m = recv()
                when (m.cmd) {
                    A_OKAY -> {
                        val s = streams[m.a1] ?: continue
                        if (s.remoteId == 0) {
                            s.remoteId = m.a0
                            s.opened.offer(true)
                        } else {
                            s.acks.offer(true)
                        }
                    }
                    A_WRTE -> {
                        val s = streams[m.a1]
                        if (s == null) {
                            send(A_CLSE, 0, m.a0, null)
                            continue
                        }
                        s.onData(m.data)
                        send(A_OKAY, m.a1, m.a0, null)
                    }
                    A_CLSE -> {
                        val s = streams.remove(m.a1) ?: continue
                        s.onClose()
                    }
                }
            }
        } catch (e: Exception) {
            if (!dead) Log.i(TAG, "link ended: $e")
        } finally {
            dead = true
            for (s in streams.values) s.onClose()
            streams.clear()
        }
    }

    internal fun forget(id: Int) {
        streams.remove(id)
    }

    /** Opens a service ("shell:...", "sync:", "localabstract:..."). Null if refused. */
    fun open(dest: String, keepData: Boolean = true): AdbStream? {
        if (dead) throw IOException("not connected")
        val s = AdbStream(this, nextId.getAndIncrement(), keepData)
        streams[s.localId] = s
        send(A_OPEN, s.localId, 0, (dest + "\u0000").toByteArray())
        val ok = s.opened.poll(10, TimeUnit.SECONDS)
        if (ok != true) {
            streams.remove(s.localId)
            return null
        }
        return s
    }

    /** Does the device still answer? A link that went away without a word shows no error by itself. */
    fun answers(): Boolean {
        val s = open("shell:exit") ?: return false
        s.close()
        return true
    }

    /** Runs a short command and returns what it printed. */
    fun shell(cmd: String): String {
        val s = open("shell:$cmd") ?: throw IOException("shell refused")
        val out = ByteArrayOutputStream()
        val buf = ByteArray(8192)
        while (true) {
            val n = s.input.read(buf)
            if (n < 0) break
            out.write(buf, 0, n)
        }
        s.close()
        return out.toString("UTF-8")
    }

    /** Pushes bytes to a file on the device (sync protocol: SEND, DATA..., DONE). */
    fun push(bytes: ByteArray, remotePath: String, mode: Int = 420) {
        val s = open("sync:") ?: throw IOException("sync refused")
        try {
            val spec = "$remotePath,${0x8000 or mode}".toByteArray()
            s.write(syncHeader("SEND", spec.size) + spec)
            var o = 0
            while (o < bytes.size) {
                val n = minOf(64 * 1024, bytes.size - o, maxPayload - 8)
                s.write(syncHeader("DATA", n) + bytes.copyOfRange(o, o + n))
                o += n
            }
            s.write(syncHeader("DONE", (System.currentTimeMillis() / 1000).toInt()))
            val r = ByteArray(8)
            var got = 0
            while (got < 8) {
                val n = s.input.read(r, got, 8 - got)
                if (n < 0) throw IOException("push: no answer")
                got += n
            }
            val id = String(r, 0, 4)
            if (id != "OKAY") throw IOException("push failed ($id)")
            s.write(syncHeader("QUIT", 0))
        } finally {
            s.close()
        }
    }

    private fun syncHeader(id: String, n: Int): ByteArray {
        val b = ByteBuffer.allocate(8).order(ByteOrder.LITTLE_ENDIAN)
        b.put(id.toByteArray()).putInt(n)
        return b.array()
    }

    fun close() {
        dead = true
        try { sock.close() } catch (_: Exception) {}
    }

    companion object {
        fun connect(host: String, port: Int, key: AdbKey, status: (String) -> Unit): MiniAdb {
            val sock = Socket()
            sock.tcpNoDelay = true
            sock.connect(InetSocketAddress(host, port), 6000)
            sock.soTimeout = 10_000
            val adb = MiniAdb(sock)
            try {
                adb.handshake(key, status)
            } catch (e: Exception) {
                adb.close()
                throw e
            }
            sock.soTimeout = 0
            Thread({ adb.loop() }, "adb-reader").start()
            return adb
        }
    }
}
