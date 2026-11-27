/**
 * cdp-sup :: Puppeteer (Node.js) Integration Example
 * =================================================
 *
 * Requirements:
 *   npm install puppeteer-core
 *
 * Run:
 *   node puppeteer_node.js
 */

const puppeteer = require('puppeteer-core');

const CDP_GATEWAY = process.env.CDP_GATEWAY || 'http://127.0.0.1:9220'; // Or LAN: http://192.168.1.X:9220

async function main() {
  const targetDomain = 'wikipedia.org';
  const endpoint = `${CDP_GATEWAY}?domain=${targetDomain}`;

  console.log(`[Puppeteer] Connecting to cdp-sup via ${endpoint}...`);

  // Puppeteer connects using browserURL
  const browser = await puppeteer.connect({
    browserURL: endpoint,
    defaultViewport: null
  });

  console.log('[Puppeteer] Connected successfully!');
  const page = await browser.newPage();

  console.log(`[Puppeteer] Navigating to https://${targetDomain}...`);
  await page.goto(`https://${targetDomain}`, { waitUntil: 'domcontentloaded' });

  const title = await page.title();
  console.log(`[Puppeteer] Page title: "${title}"`);

  await page.close();
  await browser.disconnect();
  console.log('[Puppeteer] Session disconnected.');
}

main().catch(console.error);
