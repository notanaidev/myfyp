// node test.js — checks the KLIPY URL is built safely.
const assert = require("node:assert");
process.env.KLIPY_KEY = "k";
const { klipyURL } = require("./server.js");
const u = (q) => new URL(klipyURL(new URLSearchParams(q)));
assert.match(u("").pathname, /\/gifs\/trending$/);
assert.match(u("q=cat").pathname, /\/gifs\/search$/);
assert.equal(u("q=cat").searchParams.get("q"), "cat");
assert.equal(u("page=999").searchParams.get("page"), "50");
assert.equal(u("page=-3").searchParams.get("page"), "1");
assert.equal(u("cid=abc/../x?y").searchParams.get("customer_id"), "abcxy");
assert.equal(u("q=" + "a".repeat(300)).searchParams.get("q").length, 100);
console.log("ok");
