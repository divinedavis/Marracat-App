// What server/relay.js needs from mailparser: readable text from an HTML-only
// order email (the forward's body and the order parser both read mail.text),
// and no crash or stall on HTML nested thousands deep. mailparser 3.15.11
// bundles its HTML packages with the domutils fixes; this pins the behaviour
// the relay depends on across that upgrade and the next ones.
import test from "node:test";
import assert from "node:assert/strict";
import { simpleParser } from "mailparser";

const head = "From: \"Must Have Joy\" <orders@joy.example>\r\nReply-To: Help <help@joy.example>\r\nTo: abc123@relay.marracat.com\r\n" +
  "Subject: A shipment from order #1042 is on the way\r\nMIME-Version: 1.0\r\nContent-Type: text/html; charset=utf-8\r\n\r\n";

test("an HTML-only order email becomes text the forward can carry", async () => {
  const html = `<html><head><style>.a{color:red}</style></head><body><h2>Your order is on the way</h2>
    <p>Hi Ada &amp; friends, <span>Order #1042</span> shipped.</p>
    <p>USPS tracking number: <a href="https://tools.usps.com/go/TrackConfirmAction?tLabels=9400111899223859301234">9400111899223859301234</a></p>
    <table><tr><td>Shea Butter &times; 2</td><td>$12.00</td></tr></table></body></html>`;
  const mail = await simpleParser(head + html);
  assert.equal(mail.from.value[0].address, "orders@joy.example");
  assert.equal(mail.replyTo.value[0].address, "help@joy.example");
  assert.equal(mail.subject, "A shipment from order #1042 is on the way");
  assert.equal(typeof mail.html, "string");
  assert.match(mail.text, /Hi Ada & friends, Order #1042 shipped\./);
  assert.match(mail.text, /9400111899223859301234/);
  assert.match(mail.text, /\[https:\/\/tools\.usps\.com\/go\/TrackConfirmAction\?tLabels=9400111899223859301234\]/);
  assert.match(mail.text, /Shea Butter × 2/);
  assert.doesNotMatch(mail.text, /color:red|<p>|<td>/, "no markup or stylesheet text in the forward");
});

test("HTML nested thousands deep is parsed quickly and does not throw", async () => {
  const deep = "<div>".repeat(5000) + "bottom" + "</div>".repeat(5000);
  const started = performance.now();
  const mail = await simpleParser(head + deep);
  assert.ok(performance.now() - started < 5000, "a nested email must not hold the relay");
  assert.equal(typeof mail.html, "string");
  assert.equal(typeof (mail.text ?? ""), "string");
});
