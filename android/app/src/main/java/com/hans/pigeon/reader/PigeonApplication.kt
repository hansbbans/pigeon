package com.hans.pigeon.reader

import android.app.Application
import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import java.io.IOException
import java.security.KeyStore
import java.security.MessageDigest
import java.util.concurrent.TimeUnit
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

class PigeonApplication : Application() {
    internal val accounts by lazy { Accounts(this) }
}

internal class ReaderSession(val db: ReaderDatabase, val api: ReaderApi) {
    val sync = ReaderSync(db, api)
}

internal interface ReaderAccounts {
    fun restore(): ReaderSession?
    fun signIn(password: String): ReaderSession
    fun signOut()
    fun schedule()
}

internal class Accounts(private val context: Context) : ReaderAccounts {
    private val vault = TokenVault(context)
    private var current: ReaderSession? = null

    @Synchronized override fun restore(): ReaderSession? =
        current ?: vault.load()?.let { open(it) }

    override fun signIn(password: String): ReaderSession {
        val token = WorkerApi().login(password)
        synchronized(this) {
            vault.store(token)
            current?.db?.close()
            return open(token)
        }
    }

    private fun open(token: String): ReaderSession {
        // The Worker issues a stable token for the installation. No credential
        // appears in a filename, preference key, log, URL or work request.
        val identity = MessageDigest.getInstance("SHA-256").digest((PIGEON + token).toByteArray())
            .joinToString("") { "%02x".format(it) }
        val db = ReaderDatabase(context, "pigeon-$identity.db")
        return ReaderSession(db, WorkerApi(token)).also { current = it }
    }

    @Synchronized override fun signOut() {
        val db = current?.db
        vault.clear()
        WorkManager.getInstance(context).cancelUniqueWork(WORK)
        current = null
        db?.close()
        db?.databaseName?.let { context.deleteDatabase(it) }
    }

    override fun schedule() {
        val request = OneTimeWorkRequestBuilder<PigeonSyncWorker>()
            .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
            .setInitialDelay(15, TimeUnit.SECONDS)
            .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 30, TimeUnit.SECONDS)
            .build()
        WorkManager.getInstance(context).enqueueUniqueWork(WORK, ExistingWorkPolicy.KEEP, request)
    }

    private companion object { const val WORK = "pigeon-pending-edits" }
}

class PigeonSyncWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {
    override suspend fun doWork(): Result = withContext(Dispatchers.IO) {
        try {
            val account = (applicationContext as PigeonApplication).accounts.restore()
                ?: return@withContext Result.success()
            if (account.db.queued() == 0) return@withContext Result.success()
            when (account.sync.refresh()) {
                SyncStatus.LOGIN, SyncStatus.LOCAL_SETTINGS -> Result.success()
                SyncStatus.OFFLINE, SyncStatus.RETRY -> Result.retry()
                SyncStatus.CURRENT -> if (account.db.queued() == 0) Result.success() else Result.retry()
            }
        } catch (_: IOException) {
            Result.retry()
        } catch (_: java.security.GeneralSecurityException) {
            Result.failure()
        }
    }
}

internal class TokenVault(context: Context, private val alias: String = "pigeon.clientlogin") {
    private val preferences = context.getSharedPreferences(alias, Context.MODE_PRIVATE)

    private fun key(): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getKey(alias, null) as? SecretKey)?.let { return it }
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        generator.init(
            KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .build()
        )
        return generator.generateKey()
    }

    fun store(token: String) {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key())
        val data = cipher.iv + cipher.doFinal(token.toByteArray())
        if (!preferences.edit().putString("credential", Base64.encodeToString(data, Base64.NO_WRAP)).commit()) {
            throw IOException("Unable to store session")
        }
    }

    fun load(): String? {
        val encoded = preferences.getString("credential", null) ?: return null
        val data = Base64.decode(encoded, Base64.NO_WRAP)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, data, 0, 12))
        return cipher.doFinal(data, 12, data.size - 12).decodeToString()
    }

    fun clear() {
        if (!preferences.edit().clear().commit()) throw IOException("Unable to clear session")
    }
}
