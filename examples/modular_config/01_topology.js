function configure(cfg) {
  return {
    watchdog: { idle_timeout_seconds: 300 },
    browsers: [
      { name: "chrome", target_port: 9222, enabled: true },
      { name: "edge", target_port: 9224, enabled: true },
      { name: "brave", target_port: 9225, enabled: true }
    ]
  };
}
