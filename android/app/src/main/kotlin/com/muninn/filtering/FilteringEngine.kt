package com.muninn.filtering

enum class RuleType { ALLOW, BLOCK, REQUIRE }
enum class RuleTarget { SENDER, BODY }
enum class MatchType { EXACT, CONTAINS, REGEX }
enum class DefaultMode { ALLOWLIST, BLOCKLIST }
enum class FilterVerdict { REJECT_BLOCK, REJECT_REQUIRE, ACCEPT_EXPLICIT_ALLOW, ACCEPT_DEFAULT, REJECT_DEFAULT }

/**
 * One rule. Semantics:
 *  - ALLOW  + SENDER: an explicit sender allow (existing behavior).
 *  - BLOCK  + SENDER: block a sender/number outright.
 *  - BLOCK  + BODY:   block when the body matches; `sender` scopes it to one number (null = any).
 *  - REQUIRE + BODY:  a positive template — "only send if the body matches"; `sender` scopes it
 *                     to one number (null = all). Requires at least one match, otherwise reject.
 */
data class FilterRule(
    val id: String,
    val type: RuleType,
    val target: RuleTarget,
    val sender: String?,
    val matchType: MatchType,
    val pattern: String,
    val enabled: Boolean = true
)

/**
 * Pure filtering engine over sender and body. Precedence:
 *   block (sender or body) > per-number/global body-require > explicit sender allow > default mode.
 * Senders may be phone numbers, short codes, or alphanumeric IDs — never assume a format.
 */
class FilteringEngine(rules: List<FilterRule>, val defaultMode: DefaultMode) {
    private val compiled: List<Pair<FilterRule, (String) -> Boolean>> =
        rules.filter { it.enabled }.mapNotNull { rule ->
            compile(rule.matchType, rule.pattern)?.let { rule to it }
        }

    fun decide(sender: String, body: String): FilterVerdict {
        // 1. Blocks win over everything.
        for ((rule, matcher) in compiled) {
            if (rule.type != RuleType.BLOCK) continue
            val hit = when (rule.target) {
                RuleTarget.SENDER -> matcher(sender)
                RuleTarget.BODY -> (rule.sender == null || rule.sender == sender) && matcher(body)
            }
            if (hit) return FilterVerdict.REJECT_BLOCK
        }
        // 2. Positive body templates: a scoped/global REQUIRE that exists must match.
        val scoped = compiled.filter { it.first.type == RuleType.REQUIRE && it.first.sender == sender }
        if (scoped.isNotEmpty() && scoped.none { it.second(body) }) return FilterVerdict.REJECT_REQUIRE
        val global = compiled.filter { it.first.type == RuleType.REQUIRE && it.first.sender == null }
        if (global.isNotEmpty() && global.none { it.second(body) }) return FilterVerdict.REJECT_REQUIRE
        // 3. Explicit sender allow.
        for ((rule, matcher) in compiled) {
            if (rule.type == RuleType.ALLOW && rule.target == RuleTarget.SENDER && matcher(sender)) {
                return FilterVerdict.ACCEPT_EXPLICIT_ALLOW
            }
        }
        // 4. Default mode.
        return if (defaultMode == DefaultMode.ALLOWLIST) FilterVerdict.REJECT_DEFAULT else FilterVerdict.ACCEPT_DEFAULT
    }

    private fun compile(type: MatchType, pattern: String): ((String) -> Boolean)? {
        if (pattern.isBlank()) return null
        return when (type) {
            MatchType.EXACT -> fun(s: String): Boolean = s == pattern
            MatchType.CONTAINS -> fun(s: String): Boolean = s.contains(pattern)
            MatchType.REGEX -> {
                val re = try { Regex(pattern) } catch (_: Exception) { return null } // invalid regex never matches
                fun(s: String): Boolean = re.containsMatchIn(s)
            }
        }
    }
}
