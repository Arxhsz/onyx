package app.onyx.client

import android.content.Context
import android.content.Intent
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.UiObject2
import androidx.test.uiautomator.Until
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/** Drives the app in the emulator against tools/demo/demo.py on the computer around it. */
@RunWith(AndroidJUnit4::class)
class AppTest {
    private val phone = UiDevice.getInstance(InstrumentationRegistry.getInstrumentation())
    private val app: Context = InstrumentationRegistry.getInstrumentation().targetContext
    private val folder = File(app.getExternalFilesDir(null), "shots").apply { mkdirs() }

    private fun shot(name: String) { Thread.sleep(900); phone.takeScreenshot(File(folder, "$name.png")) }
    private fun allow() { phone.wait(Until.findObject(By.res("com.android.permissioncontroller:id/permission_allow_button")), 60000)?.click() }

    /** A button of the page: its name is the text on some versions of the web view, and the description on others. */
    private fun named(name: String, most: Long = 8000): UiObject2? {
        val end = System.currentTimeMillis() + most
        while (System.currentTimeMillis() < end) {
            (phone.findObject(By.desc(name)) ?: phone.findObject(By.text(name)))?.let { return it }
            Thread.sleep(200)
        }
        return null
    }

    @Test
    fun addressSignInChatAndAlert() = try { walk() } catch (e: Throwable) { shot("android-failed"); phone.dumpWindowHierarchy(File(folder, "failed.xml")); throw e }

    private fun walk() {
        val start = app.packageManager.getLaunchIntentForPackage(app.packageName)!!.addFlags(Intent.FLAG_ACTIVITY_CLEAR_TASK or Intent.FLAG_ACTIVITY_NEW_TASK)
        app.startActivity(start)
        assertNotNull("asks for the address first", phone.wait(Until.findObject(By.textContains("Where is your Onyx")), 60000))
        shot("android-address")
        phone.findObject(By.clazz("android.widget.EditText")).text = "http://evil.example"
        phone.findObject(By.text("Connect")).click()
        assertNotNull("plain http to another computer is refused", phone.wait(Until.findObject(By.textContains("not an address")), 20000))
        phone.findObject(By.clazz("android.widget.EditText")).text = "http://10.0.2.2:8787"
        phone.findObject(By.text("Connect")).click()

        val passcode = phone.wait(Until.findObject(By.clazz("android.widget.EditText")), 30000)
        assertNotNull("the sign-in shows", phone.wait(Until.findObject(By.text("Continue")), 30000))
        phone.findObject(By.clazz("android.widget.EditText")).text = "demo-pass"
        shot("android-signin")
        phone.findObject(By.text("Continue")).click()
        assertNotNull(passcode)

        val box = phone.wait(Until.findObject(By.clazz("android.widget.EditText").hintContains("Ask")), 30000) ?: phone.wait(Until.findObject(By.clazz("android.widget.EditText")), 20000)
        assertNotNull("the chat opens", box)
        shot("android-chat")
        box.click()
        box.text = "Hello from Android"
        Thread.sleep(500)
        named("Send", 30000)!!.click()
        allow()  // alerts are asked for once, when the first reply is on its way
        assertNotNull("the answer arrives", phone.wait(Until.findObject(By.textContains("your own PC")), 120000))
        shot("android-answer")

        // the pictures of a chat stay in the app, one after the other
        named("Chats", 30000)!!.click()
        val chat = phone.wait(Until.findObject(By.textContains("Lighthouses")), 30000)
        assertNotNull("the list of chats", chat)
        shot("android-list")
        chat.click()
        Thread.sleep(2500)
        phone.click(phone.displayWidth * 19 / 20, phone.displayHeight / 2)  // the list stays open on purpose; a tap beside it closes it
        Thread.sleep(1500)
        repeat(2) { phone.swipe(phone.displayWidth / 2, phone.displayHeight * 4 / 10, phone.displayWidth / 2, phone.displayHeight * 8 / 10, 20); Thread.sleep(700) }  // up to the pictures
        val tile = named("Open picture", 30000)
        assertNotNull("pictures in the chat", tile)
        shot("android-pictures")
        tile!!.click()
        assertNotNull("the first of three", phone.wait(Until.findObject(By.textContains("1 of 3")), 30000))
        phone.swipe(phone.displayWidth * 9 / 10, phone.displayHeight / 2, phone.displayWidth / 10, phone.displayHeight / 2, 12)
        assertNotNull("a swipe brings the next one", phone.wait(Until.findObject(By.textContains("2 of 3")), 20000))
        shot("android-viewer")
        phone.pressBack()
        assertTrue("the back button closes only the picture", phone.wait(Until.gone(By.textContains("2 of 3")), 20000))
        assertNotNull(phone.wait(Until.findObject(By.clazz("android.widget.EditText")), 20000))

        // away from the app: it goes on, and tells when the reply is there
        phone.findObject(By.clazz("android.widget.EditText")).text = "And once more"
        Thread.sleep(500)
        named("Send", 30000)!!.click()
        Thread.sleep(1200)
        shot("android-sent")
        phone.pressHome()
        phone.openNotification()
        assertNotNull("an alert when the reply is there", phone.wait(Until.findObject(By.textContains("The reply is there")), 90000))
        shot("android-alert")
        phone.findObject(By.textContains("The reply is there")).click()
        assertTrue("the alert opens the app", phone.wait(Until.hasObject(By.pkg(app.packageName)), 30000))
    }
}
