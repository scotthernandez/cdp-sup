/**
 * cdp-sup :: Playwright (Node.js / TypeScript) Integration Example
 * ===============================================================
 *
 * Requirements:
 *   npm install playwright
 *
 * Run:
 *   node playwright_node.js
 */

const { chromium } = require('playwright');

const CDP_GATEWAY = process.env.CDP_GATEWAY || 'http://127.0.0.1:9220'; // Or LAN: http://192.168.1.X:9220

async function main() {
  const targetDomain = 'github.com';
  const endpoint = `${CDP_GATEWAY}?domain=${targetDomain}`;

  console.log(`[Playwright-Node] Connecting to cdp-sup via ${endpoint}...`);

  // Connects to cdp-sup; browser is launched on-demand (lazy) if not already running
  const browser = await chromium.connectOverCDP(endpoint);
  console.log(`[Playwright-Node] Connected to browser version: ${browser.version()}`);

  const context = browser.contexts()[0] || await browser.newContext();
  const page = await context.newPage();

  console.log(`[Playwright-Node] Navigating to https://${targetDomain}...`);
  await page.goto(`https://${targetDomain}`, { waitUntil: 'domcontentloaded' });

  const title = await page.title();
  console.log(`[Playwright-Node] Page title: "${title}"`);

  // Tab cleanup
  await page.close();
  await browser.close();
  console.log('[Playwright-Node] Done!');
}

main().catch(console.error);
