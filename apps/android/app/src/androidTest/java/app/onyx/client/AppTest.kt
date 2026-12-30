package app.onyx.client

import android.content.Context
import android.content.Intent
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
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
    private fun allow() { phone.wait(Until.findObject(By.res("com.android.permissioncontroller:id/permission_allow_button")), 4000)?.click() }

    @Test
    fun addressSignInChatAndAlert() {
        val start = app.packageManager.getLaunchIntentForPackage(app.packageName)!!.addFlags(Intent.FLAG_ACTIVITY_CLEAR_TASK or Intent.FLAG_ACTIVITY_NEW_TASK)
        app.startActivity(start)
        assertNotNull("asks for the address first", phone.wait(Until.findObject(By.textContains("Where is your Onyx")), 20000))
        shot("android-address")
        phone.findObject(By.clazz("android.widget.EditText")).text = "http://evil.example"
        phone.findObject(By.text("Connect")).click()
        assertNotNull("plain http to another computer is refused", phone.wait(Until.findObject(By.textContains("not an address")), 5000))
        phone.findObject(By.clazz("android.widget.EditText")).text = "http://10.0.2.2:8787"
        phone.findObject(By.text("Connect")).click()

        val passcode = phone.wait(Until.findObject(By.clazz("android.widget.EditText")), 30000)
        assertNotNull("the sign-in shows", phone.wait(Until.findObject(By.text("Continue")), 30000))
        phone.findObject(By.clazz("android.widget.EditText")).text = "demo-pass"
        shot("android-signin")
        phone.findObject(By.text("Continue")).click()
        assertNotNull(passcode)

        val box = phone.wait(Until.findObject(By.clazz("android.widget.EditText").hintContains("Ask")), 30000) ?: phone.wait(Until.findObject(By.clazz("android.widget.EditText")), 5000)
        assertNotNull("the chat opens", box)
        shot("android-chat")
        box.click()
        box.text = "Hello from Android"
        Thread.sleep(500)
        phone.wait(Until.findObject(By.desc("Send")), 5000)?.click() ?: phone.wait(Until.findObject(By.text("Send")), 3000)!!.click()
        allow()  // alerts are asked for once, when the first reply is on its way
        assertNotNull("the answer arrives", phone.wait(Until.findObject(By.textContains("your own PC")), 30000))
        shot("android-answer")

        // away from the app: it goes on, and tells when the reply is there
        phone.findObject(By.clazz("android.widget.EditText")).text = "And once more"
        Thread.sleep(500)
        (phone.findObject(By.desc("Send")) ?: phone.findObject(By.text("Send"))).click()
        Thread.sleep(1200)
        phone.pressHome()
        phone.openNotification()
        assertNotNull("an alert when the reply is there", phone.wait(Until.findObject(By.textContains("The reply is there")), 40000))
        shot("android-alert")
        phone.findObject(By.textContains("The reply is there")).click()
        assertTrue("the alert opens the app", phone.wait(Until.hasObject(By.pkg(app.packageName)), 10000))
    }
}
