// Direct live end-to-end WebSocket test for cdp-sup Gateway (:9220)
const res = await fetch("http://127.0.0.1:9220/json/version");
const ver = await res.json();
console.log("✔ Connected to Gateway! Browser:", ver.Browser);
console.log("✔ WebSocket URL:", ver.webSocketDebuggerUrl);

const ws = new WebSocket(ver.webSocketDebuggerUrl);

ws.addEventListener("open", () => {
  console.log("✔ WebSocket connection established to :9220!");
  ws.send(JSON.stringify({ id: 42, method: "Target.getTargets" }));
});

ws.addEventListener("message", (event) => {
  const data = JSON.parse(event.data);
  if (data.id === 42) {
    console.log(`✔ CDP Target.getTargets received! Total targets: ${data.result.targetInfos.length}`);
    for (const target of data.result.targetInfos) {
      console.log(`   - Target: [${target.type}] ${target.title || target.url}`);
    }
    ws.close();
    process.exit(0);
  }
});

ws.addEventListener("error", (err) => {
  console.error("✖ WebSocket error:", err);
  process.exit(1);
});

setTimeout(() => {
  console.error("✖ Timeout waiting for CDP response");
  process.exit(1);
}, 5000);
