#!/usr/bin/env python3
"""
cdp-sup :: Playwright (Python) Integration Example
==================================================

Demonstrates connecting Playwright to cdp-sup via:
  1. Unified Gateway (Port 9220): Automatic least-tabs load balancing & domain routing
  2. Direct 1:1 Bridge (e.g. Port 9222): Dedicated direct connection to Chrome

Requirements:
  pip install playwright
"""

import asyncio
from playwright.async_api import async_playwright

CDP_GATEWAY = "http://127.0.0.1:9220"   # Or remote LAN IP: http://192.168.1.X:9220
CDP_CHROME  = "http://127.0.0.1:9222"   # Direct transparent bridge to Chrome


async def run_gateway_example():
    """
    Connect via the Unified Gateway (Port 9220).
    The '?domain=' query parameter acts as a routing hint for cdp-sup's route() hook.
    """
    print("[Playwright] Connecting to cdp-sup Unified Gateway...")
    target_domain = "example.com"
    endpoint_url = f"{CDP_GATEWAY}?domain={target_domain}"

    async with async_playwright() as p:
        # connect_over_cdp connects to cdp-sup, which spawns the browser on-demand (lazy launch)
        browser = await p.chromium.connect_over_cdp(endpoint_url)
        print(f"[Playwright] Connected! Browser version: {browser.version}")

        # Reuse existing context or create a new page
        context = browser.contexts[0] if browser.contexts else await browser.new_context()
        page = await context.new_page()

        print(f"[Playwright] Navigating to https://{target_domain}...")
        await page.goto(f"https://{target_domain}", wait_until="domcontentloaded", timeout=30000)
        title = await page.title()
        print(f"[Playwright] Page loaded successfully: '{title}'")

        # Close page when done (cdp-sup's should_reap hook also reaps orphaned tabs automatically)
        await page.close()
        await browser.close()
        print("[Playwright] Gateway session closed cleanly.")


async def run_direct_bridge_example():
    """
    Connect directly to a specific browser bridge (e.g. Chrome on 9222, Edge on 9224, Brave on 9225).
    Bypasses Gateway domain routing while still benefiting from cdp-sup's lazy launching.
    """
    print("\n[Playwright] Connecting directly to Chrome bridge on port 9222...")
    async with async_playwright() as p:
        browser = await p.chromium.connect_over_cdp(CDP_CHROME)
        context = browser.contexts[0] if browser.contexts else await browser.new_context()
        page = await context.new_page()

        await page.goto("https://httpbin.org/headers", wait_until="domcontentloaded")
        content = await page.text_content("pre")
        print(f"[Playwright] Direct Chrome response:\n{content[:200]}...")

        await page.close()
        await browser.close()
        print("[Playwright] Direct bridge session closed.")


async def main():
    await run_gateway_example()
    await run_direct_bridge_example()


if __name__ == "__main__":
    asyncio.run(main())
