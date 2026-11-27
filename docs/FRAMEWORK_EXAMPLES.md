# Client Framework Integration Guide 🤖

`cdp-sup` provides seamless connectivity for any Chrome DevTools Protocol (CDP) client library or framework. Clients can connect either to the **Unified Gateway (Port 9220)** for dynamic load-balancing and domain routing, or directly to **Individual Transparent Bridges (e.g. Ports 9222, 9224, 9225)**.

---

## 📑 Quick Navigation
1. [Playwright (Python)](#1-playwright-python)
2. [Playwright (Node.js / TypeScript)](#2-playwright-nodejs--typescript)
3. [Puppeteer (Node.js)](#3-puppeteer-nodejs)
4. [Selenium / Undetected-Chromedriver (Python)](#4-selenium--undetected-chromedriver-python)
5. [Raw HTTP & WebSocket Clients](#5-raw-http--websocket-clients)
6. [Supported CDP Browsers](#6-supported-cdp-browsers)

---

## 1. Playwright (Python)

Playwright connects natively using `connect_over_cdp()`.

### Unified Gateway with Domain Routing Hint
```python
import asyncio
from playwright.async_api import async_playwright

async def run():
    async with async_playwright() as p:
        # Pass ?domain= hint so cdp-sup can invoke route(ctx)
        browser = await p.chromium.connect_over_cdp("http://127.0.0.1:9220?domain=target-site.com")
        
        # Reuse default context or create a new page
        context = browser.contexts[0] if browser.contexts else await browser.new_context()
        page = await context.new_page()
        
        await page.goto("https://target-site.com")
        print("Page Title:", await page.title())
        
        await page.close()
        await browser.close()

asyncio.run(run())
```

### Direct Dedicated Bridge Connection (e.g. Chrome on 9222)
```python
browser = await p.chromium.connect_over_cdp("http://127.0.0.1:9222")
```

---

## 2. Playwright (Node.js / TypeScript)

```javascript
const { chromium } = require('playwright');

async function main() {
  const browser = await chromium.connectOverCDP('http://127.0.0.1:9220?domain=target-site.com');
  const context = browser.contexts()[0] || await browser.newContext();
  const page = await context.newPage();

  await page.goto('https://target-site.com');
  console.log('Title:', await page.title());

  await page.close();
  await browser.close();
}

main();
```

---

## 3. Puppeteer (Node.js)

Puppeteer connects directly using `browserURL`:

```javascript
const puppeteer = require('puppeteer-core');

async function main() {
  const browser = await puppeteer.connect({
    browserURL: 'http://127.0.0.1:9220?domain=target-site.com',
    defaultViewport: null
  });

  const page = await browser.newPage();
  await page.goto('https://target-site.com');
  console.log('Title:', await page.title());

  await page.close();
  await browser.disconnect();
}

main();
```

---

## 4. Selenium / Undetected-Chromedriver (Python)

Selenium attaches to an existing browser instance using `debuggerAddress`:

```python
from selenium import webdriver
from selenium.webdriver.chrome.options import Options

options = Options()
# Attach to cdp-sup Unified Gateway or direct port
options.debugger_address = "127.0.0.1:9220"

driver = webdriver.Chrome(options=options)
try:
    driver.get("https://target-site.com")
    print("Title:", driver.title)
finally:
    driver.quit() # Detaches client session; does not kill background browser
```

---

## 5. Raw HTTP & WebSocket Clients

If you are building custom scraping pipelines or lightweight monitoring tools, you can query `cdp-sup` directly over HTTP:

### Inspect Pool Health & Status
```bash
curl http://127.0.0.1:9220/status
```
Returns:
```json
{
  "status": "ok",
  "uptime_seconds": 124,
  "browsers": [
    { "name": "chrome", "target_port": 9222, "is_healthy": true, "tab_count": 1 },
    { "name": "edge", "target_port": 9224, "is_healthy": true, "tab_count": 0 },
    { "name": "brave", "target_port": 9225, "is_healthy": true, "tab_count": 0 }
  ]
}
```

### Fetch Active Tabs / Targets
```bash
curl http://127.0.0.1:9220/json/list
```

### Connect Browser-Level WebSocket Session
```bash
# Obtain Chrome-compliant /devtools/browser/<guid> webSocketDebuggerUrl
curl http://127.0.0.1:9220/json/version
# Connect via ws://127.0.0.1:9220/devtools/browser/<guid>
```

### Lightweight Ephemeral Page Session (No `Target.attachToTarget` Boilerplate)
Simple scripts or LLM agents that only want to send top-level `Page.*` / `Runtime.*` commands to a private tab can connect directly to `/devtools/page/new`. `cdp-sup` wakes an idle browser if needed, opens a dedicated isolated tab, bridges commands directly, and closes the tab automatically when the WebSocket disconnects (append `?keep=1` to keep it open):
```javascript
import WebSocket from 'ws';

const ws = new WebSocket('ws://127.0.0.1:9220/devtools/page/new?domain=target-site.com');
ws.once('open', () => {
  ws.send(JSON.stringify({ id: 1, method: 'Page.navigate', params: { url: 'https://example.com' } }));
});
// Closing `ws` automatically closes the allocated tab.
```

---

## 6. Supported CDP Browsers

`cdp-sup` automatically detects and manages the following Chromium-based browsers across **Windows**, **macOS**, and **Linux**:

| Browser | Auto-Discovery Support | Custom Environment Override | Default Direct Port |
| :--- | :--- | :--- | :--- |
| **Google Chrome** | Windows, macOS, Linux | `CHROME_PATH` | `9222` |
| **Microsoft Edge** | Windows, macOS, Linux | `EDGE_PATH` | `9224` |
| **Brave Browser** | Windows, macOS, Linux | `BRAVE_PATH` | `9225` |
| **Chromium** (Open-Source / Ungoogled) | Windows, macOS, Linux, Snap | `CHROMIUM_PATH` | Auto |
| **Vivaldi** | Windows, macOS, Linux | `VIVALDI_PATH` | Auto |
| **Opera / Opera GX** | Windows, macOS, Linux | `OPERA_PATH` | Auto |
| **Arc** | Windows, macOS | `ARC_PATH` | Auto |
| **Thorium** | Windows, macOS, Linux | `THORIUM_PATH` | Auto |
