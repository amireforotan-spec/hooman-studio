package io.github.foadsf.parallax.server

import android.content.Context

object ServerConfig {
    private const val PREFS = "hooman_server"
    private const val KEY = "base_url"
    const val DEFAULT = "http://192.168.1.100:8000"

    fun get(ctx: Context): String =
        ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .getString(KEY, DEFAULT)?.trim().orEmpty().ifEmpty { DEFAULT }

    fun set(ctx: Context, url: String) {
        ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
            .putString(KEY, url.trim().trimEnd('/')).apply()
    }
}
