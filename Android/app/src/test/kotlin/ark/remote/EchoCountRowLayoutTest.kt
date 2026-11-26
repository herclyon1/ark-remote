package ark.remote

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.width
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.test.getUnclippedBoundsInRoot
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.height
import androidx.compose.ui.unit.width
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.annotation.Config
import skip.lib.arrayOf
import skip.ui.Alignment
import skip.ui.Binding
import skip.ui.ComposeBuilder
import skip.ui.ComposeContext
import skip.ui.Font
import skip.ui.HStack
import skip.ui.HorizontalAlignment
import skip.ui.Text
import skip.ui.TextAlignment
import skip.ui.TextField
import skip.ui.VStack

/// StatusPage's 「要几个」 row on Android (skip-ui): without .layoutImplementationVersion(0), skip-ui's HStackRow (v2)
/// splits two flexible children 50/50 when rowTitle carries maxWidth = .infinity (or even when a VStack of Texts
/// exceeds half the row beside TextField's fillWidth), squeezing 「这一趟捡满这么多才停」 onto extra lines.
/// With .layoutImplementationVersion(0) and a non-expanding title VStack, HStack renders a Compose Row that measures
/// the unweighted title first and gives TextField's fillWidth weight(1) for the remaining space.
@RunWith(AndroidJUnit4::class)
@Config(sdk = [36], application = android.app.Application::class)
class EchoCountRowLayoutTest {
    @get:Rule val rule = createComposeRule()

    private val titleText = "要几个"
    private val hintText = "这一趟捡满这么多才停"

    @Test
    fun echoCountRowKeepsTitleUnwrappedAndGivesFieldRemainingWidth() {
        var value = "30"
        val rowWidth = 260.dp
        val referenceHint = "单行基准这一趟捡满这"   // same 10-char CJK length as hintText, unconstrained

        rule.setContent {
            val root = remember { ComposeContext() }
            Column {
                // Unconstrained single-line reference with identical character count & footnote font.
                Box(modifier = Modifier.width(600.dp)) {
                    Text(verbatim = referenceHint).font(Font.footnote).Compose(root)
                }
                // Fixed layout matching StatusPage.swift: unweighted title VStack + TextField in
                // HStack(spacing: 12).layoutImplementationVersion(0).
                Box(modifier = Modifier.width(rowWidth)) {
                    HStack(spacing = 12.0) {
                        ComposeBuilder(bridgedViews = arrayOf(
                            VStack(alignment = HorizontalAlignment.leading, spacing = 2.0) {
                                ComposeBuilder(bridgedViews = arrayOf(
                                    Text(verbatim = titleText),
                                    Text(verbatim = hintText).font(Font.footnote)
                                ))
                            },
                            TextField(
                                title = titleText,
                                text = Binding(get = { value }, set = { value = it }),
                                prompt = Text(verbatim = "1–500")
                            ).multilineTextAlignment(TextAlignment.trailing)
                        ))
                    }.layoutImplementationVersion(0).Compose(root)
                }
            }
        }
        rule.waitForIdle()

        val refBounds = rule.onNodeWithText(referenceHint).getUnclippedBoundsInRoot()
        val hintBounds = rule.onNodeWithText(hintText).getUnclippedBoundsInRoot()
        val fieldBounds = rule.onNodeWithText("30").getUnclippedBoundsInRoot()

        // The hint stays on a single line (no squeeze wrapping onto 2+ lines).
        assertTrue(
            "expected single-line hint height (~${refBounds.height}), got ${hintBounds.height} (width=${hintBounds.width}, refWidth=${refBounds.width})",
            hintBounds.height <= refBounds.height + 2.dp
        )
        // The TextField sits trailing beside the title with the HStack's 12 dp spacing and usable remaining width.
        assertTrue(
            "expected field left (${fieldBounds.left}) >= hint right (${hintBounds.right}) + 11.dp",
            fieldBounds.left >= hintBounds.right + 11.dp
        )
        assertTrue(
            "expected usable field width >= 60.dp, got ${fieldBounds.width}",
            fieldBounds.width >= 60.dp
        )
        assertTrue(
            "expected field right (${fieldBounds.right}) <= rowWidth ($rowWidth) + 1.dp",
            fieldBounds.right <= rowWidth + 1.dp
        )
    }

    @Test
    fun oldMaxWidthInfinityTitleBesideTextFieldSqueezesTitleToHalfRow() {
        var value = "30"
        val rowWidth = 260.dp

        rule.setContent {
            val root = remember { ComposeContext() }
            Box(modifier = Modifier.width(rowWidth)) {
                HStack(spacing = 12.0) {
                    ComposeBuilder(bridgedViews = arrayOf(
                        VStack(alignment = HorizontalAlignment.leading, spacing = 2.0) {
                            ComposeBuilder(bridgedViews = arrayOf(
                                Text(verbatim = titleText),
                                Text(verbatim = hintText).font(Font.footnote)
                            ))
                        }.frame(maxWidth = Double.POSITIVE_INFINITY, alignment = Alignment.leading),
                        TextField(
                            title = titleText,
                            text = Binding(get = { value }, set = { value = it }),
                            prompt = Text(verbatim = "1–500")
                        ).multilineTextAlignment(TextAlignment.trailing)
                            .frame(maxWidth = Double.POSITIVE_INFINITY, alignment = Alignment.trailing)
                    ))
                }.Compose(root)
            }
        }
        rule.waitForIdle()

        val hintBounds = rule.onNodeWithText(hintText).getUnclippedBoundsInRoot()
        // Reproduces ed530a6 regression: HStackRow (v2) caps the title half at ~ (260 - 12) / 2 = 124 dp.
        assertTrue(
            "expected old v2 50/50 split to cap hint width <= 130.dp, got ${hintBounds.width}",
            hintBounds.width <= 130.dp
        )
    }
}
