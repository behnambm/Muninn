package com.muninn

import com.muninn.filtering.DefaultMode
import com.muninn.filtering.FilterRule
import com.muninn.filtering.FilteringEngine
import com.muninn.filtering.FilterVerdict
import com.muninn.filtering.MatchType
import com.muninn.filtering.RuleTarget
import com.muninn.filtering.RuleType
import org.junit.Assert.assertEquals
import org.junit.Test

class FilteringEngineTest {
    private fun sender(id: String, type: RuleType, match: MatchType, pattern: String, enabled: Boolean = true) =
        FilterRule(id, type, RuleTarget.SENDER, null, match, pattern, enabled)
    private fun body(id: String, type: RuleType, sender: String?, match: MatchType, pattern: String, enabled: Boolean = true) =
        FilterRule(id, type, RuleTarget.BODY, sender, match, pattern, enabled)

    @Test fun blockOverridesAllow() {
        val rules = listOf(sender("a", RuleType.ALLOW, MatchType.EXACT, "Bank"), sender("b", RuleType.BLOCK, MatchType.CONTAINS, "OTP"))
        assertEquals(FilterVerdict.REJECT_BLOCK, FilteringEngine(rules, DefaultMode.BLOCKLIST).decide("BankOTP", "hi"))
    }

    @Test fun explicitAllow() {
        assertEquals(FilterVerdict.ACCEPT_EXPLICIT_ALLOW, FilteringEngine(listOf(sender("a", RuleType.ALLOW, MatchType.EXACT, "Bank")), DefaultMode.ALLOWLIST).decide("Bank", "hi"))
    }

    @Test fun allowlistRejectsUnmatched() {
        assertEquals(FilterVerdict.REJECT_DEFAULT, FilteringEngine(listOf(sender("a", RuleType.ALLOW, MatchType.EXACT, "Bank")), DefaultMode.ALLOWLIST).decide("Other", "hi"))
    }

    @Test fun blocklistAcceptsUnmatched() {
        assertEquals(FilterVerdict.ACCEPT_DEFAULT, FilteringEngine(listOf(sender("b", RuleType.BLOCK, MatchType.CONTAINS, "OTP")), DefaultMode.BLOCKLIST).decide("Other", "hi"))
    }

    @Test fun invalidRegexNeverMatches() {
        val bad = sender("r", RuleType.BLOCK, MatchType.REGEX, "([unclosed")
        assertEquals(FilterVerdict.ACCEPT_DEFAULT, FilteringEngine(listOf(bad), DefaultMode.BLOCKLIST).decide("anything", "hi"))
    }

    @Test fun validRegexMatches() {
        val re = sender("r", RuleType.ALLOW, MatchType.REGEX, "^\\+98\\d{10}$")
        assertEquals(FilterVerdict.ACCEPT_EXPLICIT_ALLOW, FilteringEngine(listOf(re), DefaultMode.ALLOWLIST).decide("+989121234567", "hi"))
    }

    @Test fun disabledRuleIgnored() {
        val re = sender("r", RuleType.BLOCK, MatchType.EXACT, "Bank", enabled = false)
        assertEquals(FilterVerdict.ACCEPT_DEFAULT, FilteringEngine(listOf(re), DefaultMode.BLOCKLIST).decide("Bank", "hi"))
    }

    @Test fun blankPatternNeverMatches() {
        val blank = sender("b", RuleType.BLOCK, MatchType.CONTAINS, "  ")
        assertEquals(FilterVerdict.ACCEPT_DEFAULT, FilteringEngine(listOf(blank), DefaultMode.BLOCKLIST).decide("X", "hi"))
    }

    @Test fun blockNumber() {
        val block = sender("b", RuleType.BLOCK, MatchType.EXACT, "09120000000")
        assertEquals(FilterVerdict.REJECT_BLOCK, FilteringEngine(listOf(block), DefaultMode.BLOCKLIST).decide("09120000000", "hello"))
    }

    @Test fun blockBodyScopedToNumber() {
        val block = body("b", RuleType.BLOCK, "09120000000", MatchType.CONTAINS, "STOP")
        val engine = FilteringEngine(listOf(block), DefaultMode.BLOCKLIST)
        assertEquals(FilterVerdict.REJECT_BLOCK, engine.decide("09120000000", "please STOP"))
        assertEquals(FilterVerdict.ACCEPT_DEFAULT, engine.decide("09120000000", "hello"))
        assertEquals(FilterVerdict.ACCEPT_DEFAULT, engine.decide("other", "please STOP"))
    }

    @Test fun requireBodyTemplatePerNumber() {
        val require = body("r", RuleType.REQUIRE, "09120000000", MatchType.CONTAINS, "Your code is")
        val engine = FilteringEngine(listOf(require), DefaultMode.BLOCKLIST)
        assertEquals(FilterVerdict.ACCEPT_DEFAULT, engine.decide("09120000000", "Your code is 223344"))
        assertEquals(FilterVerdict.REJECT_REQUIRE, engine.decide("09120000000", "random message"))
        assertEquals(FilterVerdict.ACCEPT_DEFAULT, engine.decide("other", "random message"))
    }

    @Test fun requireBodyTemplateGlobal() {
        val require = body("r", RuleType.REQUIRE, null, MatchType.CONTAINS, "OTP")
        val engine = FilteringEngine(listOf(require), DefaultMode.BLOCKLIST)
        assertEquals(FilterVerdict.ACCEPT_DEFAULT, engine.decide("any", "Your OTP is 123456"))
        assertEquals(FilterVerdict.REJECT_REQUIRE, engine.decide("any", "hello"))
    }

    @Test fun blockWinsOverRequire() {
        val rules = listOf(
            body("r", RuleType.REQUIRE, "X", MatchType.CONTAINS, "code"),
            body("b", RuleType.BLOCK, "X", MatchType.CONTAINS, "never")
        )
        assertEquals(FilterVerdict.REJECT_BLOCK, FilteringEngine(rules, DefaultMode.BLOCKLIST).decide("X", "never code"))
    }
}
