function route(ctx) {
  if (ctx.request.domain && ctx.request.domain.includes("modular.test")) {
    return ctx.browsers.find(b => b.name === "chrome");
  }
  return ctx.strategy.least_tabs;
}

function on_challenge(ctx) {
  return "failover";
}

function should_reap(ctx) {
  if (!ctx.can_reap) return false;
  return ctx.tab.is_blank;
}

function init_browser(ctx) {
  return {
    flags: ['--no-first-run', '--no-default-browser-check']
  };
}
