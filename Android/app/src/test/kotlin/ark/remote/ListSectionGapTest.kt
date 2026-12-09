package ark.remote

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.getUnclippedBoundsInRoot
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.unit.dp
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.annotation.Config
import skip.lib.arrayOf
import skip.ui.ComposeBuilder
import skip.ui.ComposeContext
import skip.ui.ComposeView
import skip.ui.EdgeInsets
import skip.ui.List
import skip.ui.Section
import skip.ui.Text

/// Pins vendored skip-ui patch 1 (Vendor/skip-ui/VENDORED.md): on Android, two grouped-list sections with no header
/// between them sit 12 dp apart (matching iOS 27 .compact and replay `layout.gap.status`'s 11–13 dp band), instead of
/// upstream skip-ui's 32 dp (8 dp empty footer + 16 dp gap + 8 dp empty header). A section with a header keeps
/// upstream's larger spacing.
@RunWith(AndroidJUnit4::class)
@Config(sdk = [36], application = android.app.Application::class)
class ListSectionGapTest {
    @get:Rule val rule = createComposeRule()

    private fun cardRow(tag: String): skip.ui.View {
        val zero = EdgeInsets(top = 0.0, leading = 0.0, bottom = 0.0, trailing = 0.0)
        return ComposeView {
            Box(modifier = Modifier.fillMaxWidth().height(48.dp).testTag(tag))
        }.listRowInsets(zero)
    }

    @Test
    fun headerlessGroupedSectionsSit12DpApartWhileTitledSectionKeepsUpstreamSpacing() {
        rule.setContent {
            val root = remember { ComposeContext() }
            Box(modifier = Modifier.size(width = 360.dp, height = 800.dp)) {
                List {
                    ComposeBuilder(bridgedViews = arrayOf(
                        Section { cardRow("sec1") },
                        Section { cardRow("sec2") },
                        Section(
                            content = { cardRow("sec3") },
                            header = { Text(verbatim = "Sec3Header") }
                        )
                    ))
                }.Compose(root)
            }
        }
        rule.waitForIdle()

        val sec1 = rule.onNodeWithTag("sec1").getUnclippedBoundsInRoot()
        val sec2 = rule.onNodeWithTag("sec2").getUnclippedBoundsInRoot()
        val sec3Header = rule.onNodeWithText("Sec3Header", ignoreCase = true).getUnclippedBoundsInRoot()
        val sec3 = rule.onNodeWithTag("sec3").getUnclippedBoundsInRoot()

        val bareGap = sec2.top - sec1.bottom
        assertEquals(
            "expected headerless section gap to be 12 dp (patch 1: 8dp empty footer + 4dp gap + 0dp bare header), got $bareGap",
            12.dp,
            bareGap
        )

        // Section 3 has a header: previous 8dp footer + 16dp upstream verticalInset gap + 8dp header top padding = 32dp
        val gapToHeader = sec3Header.top - sec2.bottom
        assertEquals("expected titled section to keep upstream 32 dp gap before header text", 32.dp, gapToHeader)

        // Header sits 8 dp above its section card (matches layout.title.* header_gap=[6, 12])
        val headerToCard = sec3.top - sec3Header.bottom
        assertTrue(
            "expected section header 6..12 dp above card, got $headerToCard",
            headerToCard >= 6.dp && headerToCard <= 12.dp
        )
    }
}
