package com.nowaddlearound.poubrowser

import java.util.Locale
import kotlin.math.abs
import kotlin.math.pow
import kotlin.math.round
import kotlin.math.truncate

/** Pure-Kotlin local arithmetic evaluator for the address bar (no network). */
object AddressCalculator {
    fun evaluate(input: String): String? {
        val trimmed = input.trim()
        if (trimmed.isEmpty() || trimmed.length > 120) return null
        val usesComma = ',' in trimmed
        val normalized = trimmed
            .replace('×', '*')
            .replace('÷', '/')
            .replace(',', '.')
        val parser = Parser(normalized)
        val value = parser.parseExpression() ?: return null
        if (!parser.hasOperator || !parser.isAtEnd || !value.isFinite() || abs(value) >= 1e15) return null
        return format(value, usesComma)
    }

    private fun format(value: Double, usesComma: Boolean): String {
        val rawRounded = round(value * 1_000_000.0) / 1_000_000.0
        val rounded = if (rawRounded == 0.0) 0.0 else rawRounded
        if (rounded == truncate(rounded) && abs(rounded) < 1e12) {
            return rounded.toLong().toString()
        }
        var text = String.format(Locale.US, "%.6f", rounded).trimEnd('0').trimEnd('.')
        if (usesComma) text = text.replace('.', ',')
        return text
    }

    private class Parser(private val chars: String) {
        private var index = 0
        var hasOperator = false
            private set

        val isAtEnd: Boolean
            get() {
                var i = index
                while (i < chars.length && chars[i].isWhitespace()) i++
                return i == chars.length
            }

        private fun skipSpaces() {
            while (index < chars.length && chars[index].isWhitespace()) index++
        }

        private fun peek(): Char? {
            skipSpaces()
            return if (index < chars.length) chars[index] else null
        }

        fun parseExpression(): Double? = parseAdditive()

        private fun parseAdditive(): Double? {
            var left = parseMultiplicative() ?: return null
            while (true) {
                val ch = peek()
                if (ch != '+' && ch != '-') break
                index++
                hasOperator = true
                val right = parseMultiplicative() ?: return null
                left = if (ch == '+') left + right else left - right
            }
            return left
        }

        private fun parseMultiplicative(): Double? {
            var left = parsePower() ?: return null
            while (true) {
                val ch = peek()
                if (ch != '*' && ch != '/') break
                index++
                hasOperator = true
                val right = parsePower() ?: return null
                if (ch == '/') {
                    if (right == 0.0) return null
                    left /= right
                } else {
                    left *= right
                }
            }
            return left
        }

        private fun parsePower(): Double? {
            var base = parseUnary() ?: return null
            if (peek() == '^') {
                index++
                hasOperator = true
                val exponent = parsePower() ?: return null
                base = base.pow(exponent)
            }
            return base
        }

        private fun parseUnary(): Double? = when (peek()) {
            '-' -> {
                index++
                parseUnary()?.let { -it }
            }
            '+' -> {
                index++
                parseUnary()
            }
            else -> parsePostfix()
        }

        private fun parsePostfix(): Double? {
            var value = parsePrimary() ?: return null
            while (peek() == '%') {
                index++
                hasOperator = true
                value /= 100.0
            }
            return value
        }

        private fun parsePrimary(): Double? {
            if (peek() == '(') {
                index++
                val inner = parseAdditive() ?: return null
                if (peek() != ')') return null
                index++
                return inner
            }
            skipSpaces()
            val start = index
            var sawDot = false
            var sawDigit = false
            while (index < chars.length) {
                val c = chars[index]
                if (c in '0'..'9') {
                    sawDigit = true
                    index++
                } else if (c == '.' && !sawDot) {
                    sawDot = true
                    index++
                } else {
                    break
                }
            }
            if (!sawDigit) return null
            return chars.substring(start, index).toDoubleOrNull()
        }
    }
}
