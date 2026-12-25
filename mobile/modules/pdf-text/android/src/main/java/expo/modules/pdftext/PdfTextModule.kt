package expo.modules.pdftext

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.net.Uri
import android.os.Build
import android.os.ParcelFileDescriptor
import android.view.textclassifier.TextClassificationManager
import android.view.textclassifier.TextLanguage
import expo.modules.kotlin.exception.CodedException
import expo.modules.kotlin.exception.Exceptions
import expo.modules.kotlin.functions.Coroutine
import expo.modules.kotlin.modules.Module
import expo.modules.kotlin.modules.ModuleDefinition
import io.legere.pdfiumandroid.PdfiumCore
import io.legere.pdfiumandroid.util.AlreadyClosedBehavior
import io.legere.pdfiumandroid.util.Config
import java.io.File
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

private const val SPEECH_AUDIO_LOST_EVENT = "onSpeechAudioLost"

class PdfTextModule : Module() {
  private val context: Context
    get() = appContext.reactContext ?: throw Exceptions.AppContextLost()

  override fun definition() = ModuleDefinition {
    Name("PdfText")

    Events(SPEECH_AUDIO_LOST_EVENT)

    AsyncFunction("extractPage") Coroutine { filePath: String, page: Int ->
      withContext(Dispatchers.IO) {
        val text = readPageText(filePath, page)
        mapOf("text" to text, "language" to detectLanguage(text))
      }
    }

    AsyncFunction("detectLanguage") Coroutine { text: String ->
      withContext(Dispatchers.IO) { detectLanguage(text) }
    }

    // The speech engine takes no audio focus, so it would talk over calls and other apps.
    AsyncFunction("startSpeechAudio") {
      if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
        audioManager?.requestAudioFocus(speechFocus) != AudioManager.AUDIOFOCUS_REQUEST_GRANTED
      ) {
        throw CodedException("ERR_AUDIO_FOCUS", "Another app is using the audio", null)
      }
    }

    AsyncFunction("endSpeechAudio") {
      if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
        audioManager?.abandonAudioFocusRequest(speechFocus)
      }
      Unit
    }
  }

  private val audioManager: AudioManager?
    get() = context.getSystemService(AudioManager::class.java)

  private val speechFocus by lazy {
    AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
      .setAudioAttributes(
        AudioAttributes.Builder()
          .setUsage(AudioAttributes.USAGE_MEDIA)
          .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
          .build()
      )
      .setOnAudioFocusChangeListener { change ->
        if (change == AudioManager.AUDIOFOCUS_LOSS || change == AudioManager.AUDIOFOCUS_LOSS_TRANSIENT) {
          sendEvent(SPEECH_AUDIO_LOST_EVENT)
        }
      }
      .build()
  }

  private fun readPageText(filePath: String, page: Int): String {
    val file = File(if (filePath.startsWith("file://")) Uri.parse(filePath).path!! else filePath)
    if (!file.exists()) {
      throw CodedException("ERR_PDF_OPEN", "Could not open the PDF", null)
    }

    return ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY).use { descriptor ->
      // The config is global: the default one makes the open viewer throw on late cleanup calls.
      PdfiumCore(config = Config(alreadyClosedBehavior = AlreadyClosedBehavior.IGNORE)).newDocument(descriptor).use { document ->
        if (page < 0 || page >= document.getPageCount()) {
          throw CodedException("ERR_PDF_PAGE", "Page $page not found in PDF", null)
        }
        document.openPage(page).use { pdfPage ->
          pdfPage.openTextPage().use { textPage ->
            val length = textPage.textPageCountChars()
            if (length > 0) textPage.textPageGetText(0, length) ?: "" else ""
          }
        }
      }
    }
  }

  private fun detectLanguage(text: String): String? {
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q || text.isBlank()) return null
    val classifier = context.getSystemService(TextClassificationManager::class.java)?.textClassifier ?: return null
    val detected = classifier.detectLanguage(TextLanguage.Request.Builder(text).build())
    return if (detected.localeHypothesisCount > 0) detected.getLocale(0).language else null
  }
}
