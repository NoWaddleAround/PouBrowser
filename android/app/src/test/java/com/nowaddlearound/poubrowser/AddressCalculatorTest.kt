package com.nowaddlearound.poubrowser

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class AddressCalculatorTest {
    @Test fun basicOperationsAndPrecedence() {
        assertEquals("7", AddressCalculator.evaluate("1 + 2 * 3"))
        assertEquals("9", AddressCalculator.evaluate("(1 + 2) * 3"))
        assertEquals("14", AddressCalculator.evaluate("2 + 3 × 4"))
        assertEquals("2.5", AddressCalculator.evaluate("5 ÷ 2"))
        assertEquals("512", AddressCalculator.evaluate("2^3^2")) // right-associative
        assertEquals("-4", AddressCalculator.evaluate("-(2 + 2)"))
        assertEquals("5", AddressCalculator.evaluate("+2 + +3"))
        assertEquals("0", AddressCalculator.evaluate("-0 + 0"))
    }

    @Test fun percentagesAndDecimals() {
        assertEquals("0.5", AddressCalculator.evaluate("50%"))
        assertEquals("25", AddressCalculator.evaluate("200 * 12.5%"))
        assertEquals("3,75", AddressCalculator.evaluate("1,5 + 2,25"))
        assertEquals("3", AddressCalculator.evaluate("1,5 + 1,5"))
        assertEquals("0.333333", AddressCalculator.evaluate("1 / 3"))
    }

    @Test fun rejectsPlainNumbersAndInvalidInput() {
        assertNull(AddressCalculator.evaluate(""))
        assertNull(AddressCalculator.evaluate("   "))
        assertNull(AddressCalculator.evaluate("42"))
        assertNull(AddressCalculator.evaluate("-42"))
        assertNull(AddressCalculator.evaluate("3.14"))
        assertNull(AddressCalculator.evaluate("1 / 0"))
        assertNull(AddressCalculator.evaluate("1 +"))
        assertNull(AddressCalculator.evaluate("(1 + 2"))
        assertNull(AddressCalculator.evaluate("1 + 2)"))
        assertNull(AddressCalculator.evaluate("2 + foo"))
        assertNull(AddressCalculator.evaluate("https://example.com"))
        assertNull(AddressCalculator.evaluate("10^20")) // >= 1e15
        assertNull(AddressCalculator.evaluate("(-1)^0.5")) // NaN
        assertNull(AddressCalculator.evaluate("1+" + "1+".repeat(60) + "1")) // > 120 chars
    }
}
