package com.tandem.app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class SecurityCodesTest {
    @Test
    fun extractsGmailOtpWithLongGreeting() {
        val title = "OpenAI"
        val text = "Your verification code\nHi there, we noticed a new sign-in attempt on your account from Chrome on Windows. Please enter the following number to continue: 847291"
        assertEquals("847291", SecurityCodes.find(title, text))
    }

    @Test
    fun extractsOutlookInboxStyleEmailOtp() {
        val title = "GitHub"
        val text = "[GitHub] Please verify your device\nVerification code: 482 913"
        assertEquals("482913", SecurityCodes.find(title, text))
    }

    @Test
    fun extractsPrefixedAndHyphenatedCodes() {
        assertEquals("123456", SecurityCodes.find("Google", "G-123456 is your Google verification code."))
        assertEquals("654321", SecurityCodes.find("Stripe", "Your temporary login code is 654-321"))
    }

    @Test
    fun ignoresNonOtpEmailsAndPrices() {
        assertNull(SecurityCodes.find("Amazon", "Your order #114-5829104 has shipped. Total: $1299"))
        assertNull(SecurityCodes.find("Calendar", "Team sync starts at 14:30 in room 2026"))
    }
}
