#!/usr/bin/env python3
"""
cdp-sup :: Selenium / Undetected-ChromeDriver Integration Example
================================================================

Requirements:
  pip install selenium

Run:
  python selenium_python.py
"""

from selenium import webdriver
from selenium.webdriver.chrome.options import Options

CDP_HOST = "127.0.0.1:9220"  # Or remote LAN: "192.168.1.X:9220"


def main():
    print(f"[Selenium] Attaching to cdp-sup via debuggerAddress {CDP_HOST}...")

    options = Options()
    # Connect directly to the existing browser session supervised by cdp-sup
    options.debugger_address = CDP_HOST

    driver = webdriver.Chrome(options=options)
    try:
        print("[Selenium] Connected! Navigating to https://httpbin.org/ip...")
        driver.get("https://httpbin.org/ip")
        print(f"[Selenium] Page Title: {driver.title}")
        print(f"[Selenium] Source snippet: {driver.page_source[:150]}...")
    finally:
        # Quit the driver connection (does not terminate the background browser process)
        driver.quit()
        print("[Selenium] Driver session detached.")


if __name__ == "__main__":
    main()
