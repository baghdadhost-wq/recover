const assert = require("node:assert/strict");
const {readFileSync} = require("node:fs");
const vm = require("node:vm");
const html = readFileSync("src/dashboard.h", "utf8");
const js = html.match(/<script>([\s\S]+?)<\/script>/)[1];
const nodes = {};
const document = {getElementById(id) { return nodes[id] ??= {value: "", textContent: ""}; }};
const requests = [];
let confirmed = false;
vm.runInNewContext(js, {
  document,
  confirm: () => confirmed,
  fetch: async (path, options) => {
    requests.push({path, options});
    return {status: 200, json: async () => ({message: "<img onerror=alert(1)>"})};
  }
});
(async () => {
  await nodes.health.onclick();
  assert.equal(requests.length, 0);
  nodes.token.value = "a".repeat(64);
  await nodes.health.onclick();
  assert.equal(requests[0].path, "/health");
  assert.equal(requests[0].options.headers.Authorization, "Bearer " + nodes.token.value);
  assert.equal(requests[0].options.redirect, "error");
  assert.equal(requests[0].options.credentials, "omit");
  assert.match(nodes.out.textContent, /<img onerror=alert\(1\)>/);
  nodes.svc = {value: "ssh"};
  nodes.restart.onclick();
  assert.equal(requests.length, 1);
  confirmed = true;
  nodes.restart.onclick();
  assert.equal(requests[1].path, "/restart/ssh");
  assert.equal(requests[1].options.method, "POST");
  assert.equal(requests[1].options.headers["X-Recovery-Confirm"], "RESTART");
  nodes.clear.onclick();
  assert.equal(nodes.token.value, "");
  console.log("PASS dashboard script checks with simulated browser and transport");
})().catch(error => { console.error(error); process.exitCode = 1; });
