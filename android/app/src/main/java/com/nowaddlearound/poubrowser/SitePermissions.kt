package com.nowaddlearound.poubrowser

internal enum class SitePermission { LOCATION, CAMERA, MICROPHONE }

internal enum class PermissionChoice { ASK, ALLOW, BLOCK }

internal object SitePermissions {
    fun key(origin: String, permission: SitePermission) = "permission.${permission.name}.$origin"

    fun choice(saved: Map<String, *>, origin: String, permission: SitePermission): PermissionChoice =
        when (saved[key(origin, permission)]) {
            PermissionChoice.ALLOW.name -> PermissionChoice.ALLOW
            true, PermissionChoice.BLOCK.name -> PermissionChoice.BLOCK
            else -> PermissionChoice.ASK
        }

    fun origins(saved: Map<String, *>): List<String> = saved.keys.mapNotNull { entry ->
        val permission = SitePermission.entries.firstOrNull { entry.startsWith(key("", it)) }
            ?: return@mapNotNull null
        val origin = entry.removePrefix(key("", permission))
        val canonical = BrowserPolicy.webUrl(origin)?.let(BrowserPolicy::permissionOrigin)
        origin.takeIf { it == canonical && choice(saved, it, permission) != PermissionChoice.ASK }
    }.distinct().sorted()

    fun requestChoice(saved: Map<String, *>, origin: String, permissions: List<SitePermission>, isPrivate: Boolean): PermissionChoice {
        val choices = permissions.map { choice(saved, origin, it) }
        return when {
            PermissionChoice.BLOCK in choices -> PermissionChoice.BLOCK
            !isPrivate && choices.isNotEmpty() && choices.all { it == PermissionChoice.ALLOW } -> PermissionChoice.ALLOW
            else -> PermissionChoice.ASK
        }
    }
}
