function test(assert) {
  const cfg = configure();
  assert.equal(cfg.browsers.length, 3, 'configure returns 3 browsers');

  const b = route({
    status: 'new',
    request: { domain: 'modular.test', client_ip: '127.0.0.1' },
    browsers: [
      { name: 'chrome', target_port: 9222, is_healthy: true, tab_count: 0 },
      { name: 'edge', target_port: 9224, is_healthy: true, tab_count: 0 }
    ],
    strategy: { least_tabs: 'least_tabs' }
  });
  assert.equal(b.name, 'chrome', 'modular.test routes to chrome');
}
