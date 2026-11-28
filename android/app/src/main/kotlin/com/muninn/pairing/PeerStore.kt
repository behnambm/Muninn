package com.muninn.pairing

import android.content.Context
import android.util.AtomicFile
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.File
import java.io.FileNotFoundException

internal class PrivatePeerStore(context: Context) : PeerStore {
    private val file = AtomicFile(File(context.noBackupFilesDir, "accepted-peer"))
    override fun get(): Peer? = try {
        DataInputStream(file.openRead()).use(PeerCodec::read)
    } catch (e: FileNotFoundException) { if (file.baseFile.exists()) throw e else null }
    override fun put(peer: Peer) {
        val out = file.startWrite()
        try { PeerCodec.write(DataOutputStream(out), peer); file.finishWrite(out) }
        catch (e: Exception) { file.failWrite(out); throw e }
        check(get() == peer) { "Pairing write was not durable" }
    }
    override fun forget() {
        // AtomicFile.delete() also removes its unfinished write and legacy backup. It returns
        // no success flag; check the physical entries without attempting to parse corrupt data.
        file.delete()
        val base = file.baseFile
        check(listOf(base, File(base.path + ".new"), File(base.path + ".bak")).none { it.exists() }) {
            "Could not remove the complete pairing record"
        }
    }
}
