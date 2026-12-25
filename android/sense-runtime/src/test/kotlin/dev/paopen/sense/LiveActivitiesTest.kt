package dev.paopen.sense

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class LiveActivitiesTest {
    // Structure from the HyperOS island developer guide. The content is synthetic.
    private fun ride(status: String, distance: String, plate: String = "京A·T0000") = """{"param_v2":{
        "protocol":1,"business":"taxi","enableFloat":true,"updatable":true,"orderId":"order-1","sequence":7,
        "ticker":"$status","tickerPic":"miui.focus.pic_ticker","aodTitle":"$status","aodPic":"miui.focus.pic_aod",
        "param_island":{"islandProperty":1,"bigIslandArea":{
          "imageTextInfoLeft":{"type":1,"picInfo":{"type":1,"pic":"miui.focus.pic_car"},
            "textInfo":{"frontTitle":"距你","title":"$distance","content":"$plate","useHighLight":false}}},
          "smallIslandArea":{"picInfo":{"type":1,"pic":"miui.focus.pic_car"}},"shareData":{"title":"分享行程"}},
        "baseInfo":{"title":"$status","content":"白色 小轿车","colorTitle":"#006EFF","type":2},
        "hintInfo":{"type":1,"title":"联系司机","actionInfo":{"action":"miui.focus.action_call","actionTitle":"呼叫"}},
        "progressInfo":{"progress":40,"colorProgress":"#FFFFFF"},
        "newArea":{"platform":"出发层 3 号门"}}}"""

    private fun state(payload: String, title: String = "占位", text: String = "打开app查看") = JSONArray().put(
        LiveActivities.item("k","org.example.ride",1,"miui.focus",title,text,LiveActivities.fields(payload)!!))
    private fun lines(state: JSONArray) = state.getJSONObject(0).getJSONArray("lines").let { a ->
        (0 until a.length()).map(a::getString)
    }

    @Test
    fun readsEveryTextOfTheIslandIncludingUnknownAreas() {
        val read = lines(state(ride("司机正在赶来","1.2公里")))
        for (text in listOf("打开app查看","司机正在赶来","距你","1.2公里","京A·T0000","白色 小轿车","呼叫","出发层 3 号门"))
            assertTrue(text,text in read)
        assertEquals(read.distinct(),read)
        assertFalse(read.any { it.startsWith("#") || it.startsWith("miui.") || it == "order-1" })
    }

    @Test
    fun keepsIdentityProgressAndFieldPaths() {
        val item = state(ride("行程中","3公里")).getJSONObject(0)
        assertEquals("taxi",item.getString("business"))
        assertEquals("order-1",item.getString("orderId"))
        val fields = item.getJSONObject("fields")
        assertEquals("3公里",fields.getString("param_island.bigIslandArea.imageTextInfoLeft.textInfo.title"))
        assertEquals(40,fields.getInt("progressInfo.progress"))
        assertFalse(fields.keys().asSequence().any { it.contains("color") || it.endsWith(".pic") || it.endsWith(".type") })
    }

    @Test
    fun readsTheOlderFlatPayloadAndRejectsBrokenOnes() {
        assertEquals(mapOf<String, Any>("title" to "直行314米","content" to "高德导航中"),
            LiveActivities.fields("""{"title":"直行314米","content":"高德导航中"}"""))
        assertNull(LiveActivities.fields("not json"))
        assertEquals(emptyMap<String, Any>(),LiveActivities.fields("{}"))
    }

    private fun visible(card: LiveActivities.Card) = LiveActivities.lines(card.fields)

    // Keys and nesting from the HarmonyOS 4 live view sample, as the listener converts them.
    private fun live(operation: Int, status: String = "司机正在赶来") = JSONObject("""{
        "notification.live.operation":$operation,"notification.live.event":"TAXI","notification.live.type":3,
        "notification.live.titleOverlay":"$status","notification.live.contentOverlay":"距您 1.2公里 | 5分钟",
        "notification.live.feature":{"notification.live.feature.progressType":0,"notification.live.feature.indicatorType":1,
          "notification.live.feature.progress":40,"notification.live.feature.progressColor":-13534473},
        "notification.live.capsule":{"notification.live.capsuleStatus":1,"notification.live.capsuleType":1,
          "notification.live.capsuleBgColor":-13534473,"notification.live.capsuleTitle":"接驾中",
          "notification.live.capsuleContent":"预计5分钟"}}""")

    @Test
    fun readsTheLiveViewFormatOfHuaweiAndHonor() {
        val card = LiveActivities.card(live(0))!!
        assertEquals("notification.live",card.source)
        assertFalse(card.ended)
        assertEquals(setOf("司机正在赶来","距您 1.2公里 | 5分钟","接驾中","预计5分钟"),visible(card).toSet())
        assertEquals(mapOf<String, Any>("business" to "TAXI","titleOverlay" to "司机正在赶来",
            "contentOverlay" to "距您 1.2公里 | 5分钟","feature.progress" to 40,
            "capsule.capsuleTitle" to "接驾中","capsule.capsuleContent" to "预计5分钟"),card.fields)
        val item = LiveActivities.item("k","org.example.ride",1,card.source,null,null,card.fields)
        assertEquals("TAXI",item.getString("business"))
        assertFalse("TAXI" in lines(JSONArray().put(item)))
    }

    @Test
    fun readsAMeizuCapsuleWithoutAnEvent() {
        val card = LiveActivities.card(JSONObject("""{"notification.live.operation":0,"notification.live.type":10,
            "notification.live.contentColor":-1,"notification.live.capsule":{"notification.live.capsuleStatus":1,
            "notification.live.capsuleType":3,"notification.live.capsuleContent":"3 分钟后到站",
            "notification.live.capsuleContentColor":-1}}"""))!!
        assertEquals(mapOf<String, Any>("capsule.capsuleContent" to "3 分钟后到站"),card.fields)
    }

    private fun superx(operation: Int = 0) = JSONObject("""{
        "notification.superx.operation":$operation,"notification.superx.scene":"TRAIN","notification.superx.template":3,
        "notification.superx.displays":65809,"notification.superx.changedRecord":12,
        "notification.superx.baseInfos":{"notification.superx.baseInfos.title":"G1234 正在检票",
          "notification.superx.baseInfos.content":"检票口 A12","notification.superx.baseInfos.subTextColor":-1},
        "notification.superx.infos":{"notification.superx.infos.leftMain":"北京南","notification.superx.infos.rightMain":"上海虹桥",
          "notification.superx.infos.midMainType":2,"notification.superx.infos.progress":10,
          "notification.superx.infos.btnTextList":["查看车票"],"notification.superx.infos.btnColorList":[-1,-2],
          "notification.superx.infos.midMainMsg":"{\"base\":1797134400000,\"countDown\":true,\"elapsedFormatMS\":\"mm:ss\"}",
          "notification.superx.infos.futureText":"12车 03F"},
        "notification.superx.island":{"island.superx.leftTemplate":1,"island.superx.showTime":180,
          "island.superx.leftInfo":{"island.superx.leftInfo.content":"A12"},
          "island.superx.rightInfo":{"island.superx.rightInfo.content":"08:30","island.superx.rightInfo.waveState":2}}}""")

    @Test
    fun readsEveryTextOfAVivoIslandIncludingUnknownFields() {
        val card = LiveActivities.card(superx())!!
        assertEquals("vivo.superx",card.source)
        assertEquals(setOf("G1234 正在检票","检票口 A12","北京南","上海虹桥","查看车票","12车 03F","A12","08:30"),visible(card).toSet())
        assertEquals("TRAIN",card.fields["business"])
        assertEquals("08:30",card.fields["island.rightInfo.content"])
        assertEquals(setOf("infos.progress","infos.midMainMsg.base"),card.fields.filterValues { it is Number }.keys)
    }

    @Test
    fun anEndedCardIsReportedAsEnded() {
        assertTrue(LiveActivities.card(live(2,"行程已结束"))!!.ended)
        assertTrue(LiveActivities.card(superx(2))!!.ended)
        assertFalse(LiveActivities.card(live(1))!!.ended)
    }

    @Test
    fun ordinaryAndStrayKeysAreNotCards() {
        assertNull(LiveActivities.card(JSONObject()))
        assertNull(LiveActivities.card(JSONObject("""{"android.title":"你好","notification.superx.versionCode":3}""")))
        assertTrue(LiveActivities.isBundleKey("notification.live.capsule"))
        assertFalse(LiveActivities.isBundleKey("miui.focus.param"))
        assertFalse(LiveActivities.isBundleKey("android.title"))
    }

    @Test
    fun aHostileBundleStaysBounded() {
        val wide = JSONObject().put("notification.live.operation",0)
        for (i in 0 until 500) wide.put("notification.live.t$i","字".repeat(4000))
        val fields = LiveActivities.card(wide)!!.fields
        assertEquals(60,fields.size)
        assertTrue(fields.values.all { (it as String).length == 300 })
        var nested = JSONObject().put("notification.live.x","深")
        repeat(100) { nested = JSONObject().put("notification.live.n",nested) }
        assertEquals(emptyMap<String, Any>(),LiveActivities.card(nested)!!.fields)
        assertEquals("a broken text is still text","{坏",
            LiveActivities.card(JSONObject().put("notification.live.operation",0).put("notification.live.titleOverlay","{坏"))!!.fields["titleOverlay"])
    }

    @Test
    fun onlyNewsChangesTheSignatureOfABundleCard() {
        val sign = { json: JSONObject -> LiveActivities.card(json)!!.let {
            LiveActivities.signature(JSONArray().put(LiveActivities.item("k","a",1,it.source,null,null,it.fields))) } }
        val closer = JSONObject(live(1).toString().replace("1.2公里 | 5分钟","800米 | 3分钟").replace("预计5分钟","预计3分钟"))
        assertEquals(sign(live(0)),sign(closer))
        assertNotEquals(sign(live(0)),sign(live(1,"司机已到达")))
    }

    @Test
    fun aHostilePayloadStaysBounded() {
        val wide = JSONObject()
        for (i in 0 until 500) wide.put("t$i","字".repeat(1000))
        val fields = LiveActivities.fields(wide.toString())!!
        assertEquals(60,fields.size)
        assertTrue(fields.values.all { (it as String).length == 300 })
        LiveActivities.fields("{\"a\":".repeat(200) + "1" + "}".repeat(200))
    }

    @Test
    fun onlyNewsChangesTheSignature() {
        val base = LiveActivities.signature(state(ride("司机正在赶来","1.2公里")))
        assertEquals(base,LiveActivities.signature(state(ride("司机正在赶来","900米"))))
        assertNotEquals(base,LiveActivities.signature(state(ride("司机已到达","900米"))))
        assertNotEquals(base,LiveActivities.signature(state(ride("司机正在赶来","1.2公里","京B·T1111"))))
        val gate = { g: String, t: String -> LiveActivities.signature(state("""{"title":"登机口 $g","content":"$t 起飞"}""")) }
        assertNotEquals(gate("B12","19:30"),gate("B15","19:30"))
        assertNotEquals(gate("B12","19:30"),gate("B12","20:10"))
    }

    @Test
    fun aRideOfTwentySecondUpdatesSendsNewsAndASlowDriftOnly() {
        val gate = LiveReportGate()
        var sent = 0
        for (i in 0 until 90) {
            val status = if (i < 30) "司机正在赶来" else if (i < 33) "司机已到达" else "行程中"
            if (gate.offer(state(ride(status,"${9000 - i * 90}米")),1_000_000L + i * 20_000) == LiveReportGate.Send) sent++
        }
        // Three states and one reading every five minutes over half an hour, instead of ninety.
        assertTrue("sent $sent",sent in 6..9)
    }

    @Test
    fun aQuickSecondChangeIsDelayedNotLost() {
        val gate = LiveReportGate()
        val now = 1_000_000L
        assertEquals(LiveReportGate.Skip,gate.offer(JSONArray(),now))
        assertEquals(LiveReportGate.Send,gate.offer(state(ride("司机正在赶来","1公里")),now))
        assertEquals(LiveReportGate.Later(15_000),gate.offer(state(ride("司机已到达","0米")),now + 5_000))
        assertEquals(LiveReportGate.Send,gate.offer(state(ride("司机已到达","0米")),now + 20_000))
        assertEquals(LiveReportGate.Skip,gate.offer(state(ride("司机已到达","0米")),now + 60_000))
        assertEquals("the end of a trip is news",LiveReportGate.Send,gate.offer(JSONArray(),now + 90_000))
        assertEquals("a clock set back",LiveReportGate.Send,gate.offer(state(ride("新行程","1公里")),now - 500_000))
    }
}
