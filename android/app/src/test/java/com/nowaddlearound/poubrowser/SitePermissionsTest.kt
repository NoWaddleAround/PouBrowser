package com.nowaddlearound.poubrowser

import com.nowaddlearound.poubrowser.PermissionChoice.*
import com.nowaddlearound.poubrowser.SitePermission.*
import org.junit.Assert.assertEquals
import org.junit.Test

class SitePermissionsTest {
    private val origin = "https://meet.example/"

    @Test fun existingBlocksAreKeptAndSettingsListOnlySavedChoices() {
        val saved = mapOf(
            "permission.LOCATION.$origin" to false,
            "permission.MICROPHONE.$origin" to true,
            "permission.CAMERA.$origin" to ALLOW.name,
            "permission.MICROPHONE.http://meet.example/" to ALLOW.name,
            "permission.CAMERA.https://meet.example/room" to ALLOW.name,
            "history" to true,
        )

        assertEquals(listOf(origin), SitePermissions.origins(saved))
        assertEquals(BLOCK, SitePermissions.choice(saved, origin, MICROPHONE))
        assertEquals(ASK, SitePermissions.choice(saved, origin, LOCATION))
        assertEquals(ALLOW, SitePermissions.choice(saved, origin, CAMERA))
    }

    @Test fun requestsNeedPermissionForEveryResourceOnTheExactOrigin() {
        val saved = mapOf(
            "permission.CAMERA.$origin" to ALLOW.name,
            "permission.MICROPHONE.$origin" to BLOCK.name,
        )

        fun decision(forOrigin: String, vararg resources: SitePermission) =
            SitePermissions.requestChoice(saved, forOrigin, resources.toList(), isPrivate = false)

        assertEquals(ALLOW, decision(origin, CAMERA))
        assertEquals(ASK, decision(origin, CAMERA, LOCATION))
        assertEquals(BLOCK, decision(origin, CAMERA, MICROPHONE))
        assertEquals(ASK, decision("https://meet.example:8443/", CAMERA))
        assertEquals(ASK, decision("https://room.meet.example/", CAMERA))
    }

    @Test fun privateTabsHonorBlocksButNeverInheritAutomaticGrants() {
        val saved = mapOf("permission.CAMERA.$origin" to ALLOW.name, "permission.LOCATION.$origin" to true)

        assertEquals(ASK, SitePermissions.requestChoice(saved, origin, listOf(CAMERA), isPrivate = true))
        assertEquals(BLOCK, SitePermissions.requestChoice(saved, origin, listOf(LOCATION), isPrivate = true))
    }
}
