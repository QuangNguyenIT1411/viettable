// Proves the 2-instance layout works before spending money on AWS. Runs inside the compose
// network (see verify-multi-instance.ps1): "lb" = ALB stand-in, app1/app2 = the two EC2 instances.
// Local data only. Prints no secrets.
import { readFileSync } from "node:fs";
import { randomUUID } from "node:crypto";
import signalR from "@microsoft/signalr";

process.env.NODE_TLS_REJECT_UNAUTHORIZED = "0"; // self-signed local certificate only
const LB = "https://lb";
const APP1 = "http://app1:8080";
const APP2 = "http://app2:8080";
const passwords = Object.fromEntries(readFileSync("/secrets/staff-passwords.txt", "utf8")
  .trim().split("\n").map(line => line.trim().split(" ")));
const results = [];
function check(name, ok, detail = "") {
  results.push({ name, ok });
  console.log(`${ok ? "PASS" : "FAIL"}  ${name}${detail ? "  (" + detail + ")" : ""}`);
}
const instance = res => res.headers.get("x-viettable-instance")?.slice(0, 8) ?? "?";
const sleep = ms => new Promise(r => setTimeout(r, ms));
function waitFor(predicate, ms) {
  return new Promise(resolve => {
    const start = Date.now();
    const timer = setInterval(() => {
      if (predicate()) { clearInterval(timer); resolve(true); }
      else if (Date.now() - start > ms) { clearInterval(timer); resolve(false); }
    }, 100);
  });
}

// 1. Load balancer spreads requests over both instances; /healthz is what the ALB probes.
const seen = new Set();
let healthy = 0;
for (let i = 0; i < 8; i++) {
  const res = await fetch(`${LB}/healthz`);
  if (res.status === 200) healthy++;
  seen.add(instance(res));
}
check("ALB /healthz 200 on every call", healthy === 8, `${healthy}/8`);
check("Requests reach 2 different instances", seen.size === 2, [...seen].join(", "));
const ready = await fetch(`${LB}/readyz`);
check("/readyz (database reachable) 200", ready.status === 200);

// 2. Staff cookie made by one instance is accepted by the other (DataProtection keys in the DB).
async function staffLogin(user) {
  const res = await fetch(`${LB}/api/gateway/staff/auth/login`, {
    method: "POST", headers: { "Content-Type": "application/json", Origin: LB },
    body: JSON.stringify({ username: user, password: passwords[user] }),
  });
  const cookies = res.headers.getSetCookie().map(c => c.split(";")[0]).join("; ");
  return { status: res.status, cookies, at: instance(res) };
}
const chef = await staffLogin("aws_chef");
check("Chef login through ALB", chef.status === 200 && chef.cookies.includes("VietTable.CloudStaff"), `instance ${chef.at}`);
const sessionInstances = new Set();
let sessionOk = 0;
for (let i = 0; i < 6; i++) {
  const res = await fetch(`${LB}/api/gateway/staff/session`, { headers: { Cookie: chef.cookies, Origin: LB } });
  const body = res.status === 200 ? await res.json() : null;
  if (res.status === 200 && JSON.stringify(body).includes("aws_chef")) sessionOk++;
  sessionInstances.add(instance(res));
}
check("Same staff cookie valid on both instances", sessionOk === 6 && sessionInstances.size === 2,
  `${sessionOk}/6 ok, instances ${[...sessionInstances].join(", ")}`);

// 3. Realtime across instances: listeners on app1, the change happens on app2 (Redis backplane).
const chefHub = new signalR.HubConnectionBuilder()
  .withUrl(`${APP1}/hubs/customer-notifications`, {
    transport: signalR.HttpTransportType.WebSockets, skipNegotiation: true, headers: { Cookie: chef.cookies },
  }).configureLogging(signalR.LogLevel.None).build();
const kitchenEvents = [];
chefHub.on("staffBranchChanged", e => kitchenEvents.push(e));
await chefHub.start();
await chefHub.invoke("SubscribeBranch", 1);

const tag = randomUUID().replace(/-/g, "").slice(0, 10);
const reg = await fetch(`${APP2}/api/mobile/v1/auth/register`, {
  method: "POST", headers: { "Content-Type": "application/json" },
  body: JSON.stringify({ name: "Khach AWS", username: `aws_${tag}`, password: `Pw-${tag}-x1`,
    phoneNumber: `09${String(Date.now()).slice(-8)}`, email: `aws_${tag}@example.com` }),
});
const auth = reg.status === 200 ? await reg.json() : {};
check("Customer register (app2)", reg.status === 200 && !!auth.accessToken, `HTTP ${reg.status}`);
const bearer = { Authorization: `Bearer ${auth.accessToken}`, "Content-Type": "application/json" };

const customerHub = new signalR.HubConnectionBuilder()
  .withUrl(`${APP1}/hubs/mobile-notifications`, {
    transport: signalR.HttpTransportType.WebSockets, skipNegotiation: true, accessTokenFactory: () => auth.accessToken,
  }).configureLogging(signalR.LogLevel.None).build();
const customerEvents = [];
customerHub.on("orderUpdated", e => customerEvents.push(e));
await customerHub.start();
check("Customer hub on app1 with WebSockets only (no negotiate)", customerHub.state === "Connected");

const qr = process.env.TABLE_QR;
const checkin = await fetch(`${APP2}/api/mobile/v1/check-ins/walk-in`, {
  method: "POST", headers: { ...bearer, "Idempotency-Key": `ci-${tag}` }, body: JSON.stringify({ qrCode: qr }),
});
const session = checkin.status === 200 ? await checkin.json() : {};
const sessionId = session.diningSessionId ?? session.sessionId ?? session.id;
check("Walk-in check-in by QR (app2)", checkin.status === 200 && sessionId > 0, `HTTP ${checkin.status}`);

const orderKey = `od-${tag}`;
const orderBody = JSON.stringify({ items: [{ dishId: Number(process.env.DISH_ID), quantity: 2 }], note: "AWS test" });
const order1 = await fetch(`${APP2}/api/mobile/v1/dining-sessions/${sessionId}/orders`, {
  method: "POST", headers: { ...bearer, "Idempotency-Key": orderKey }, body: orderBody });
const o1 = order1.status === 200 ? await order1.json() : {};
check("Order created (app2)", order1.status === 200 && o1.orderId > 0, `HTTP ${order1.status}`);
check("Kitchen on app1 got staffBranchChanged from app2",
  await waitFor(() => kitchenEvents.some(e => e.branchId === 1 && e.topics?.includes("orders")), 5000));
check("Customer on app1 got orderUpdated from app2",
  await waitFor(() => customerEvents.some(e => e.orderId === o1.orderId), 5000));

// 4. Duplicate prevention: same Idempotency-Key retried on the OTHER instance -> same order, no copy.
const order2 = await fetch(`${APP1}/api/mobile/v1/dining-sessions/${sessionId}/orders`, {
  method: "POST", headers: { ...bearer, "Idempotency-Key": orderKey }, body: orderBody });
const o2 = order2.status === 200 ? await order2.json() : {};
check("Retry with same key on app1 returns the same order", order2.status === 200 && o2.orderId === o1.orderId,
  `${o1.orderId} vs ${o2.orderId}`);
const list = await fetch(`${LB}/api/mobile/v1/orders`, { headers: bearer });
const listBody = list.status === 200 ? await list.json() : {};
const orders = (listBody.items ?? listBody).filter?.(o => (o.diningSessionId ?? o.sessionId) === sessionId) ?? [];
check("Only 1 order exists in the session", orders.length === 1, `${orders.length} order(s)`);

// 5. Dish images: sample image redirects to the CDN path, admin upload lands in the shared bucket.
const img = await fetch(`${LB}/images/dishes/banh-mi-op-la.jpg`, { redirect: "manual" });
const location = img.headers.get("location") ?? "";
check("/images/... redirects to CDN canonical-v1 path", img.status === 302 &&
  location === "https://media.viettable.invalid/canonical-v1/images/dishes/banh-mi-op-la.jpg", `HTTP ${img.status}`);
const sample = await fetch("http://s3:9090/viettable-media/canonical-v1/images/dishes/banh-mi-op-la.jpg", { method: "HEAD" });
check("Sample image present in S3 bucket", sample.status === 200);

const admin = await staffLogin("aws_admin");
const form = new FormData();
form.set("Name", `Mon AWS ${tag}`); form.set("Price", "45000"); form.set("CategoryId", "1");
form.set("Available", "true"); form.set("IsActive", "true");
form.set("ImageFile", new Blob([readFileSync("/images/dishes/banh-mi-op-la.jpg")], { type: "image/jpeg" }), "mon.jpg");
const upload = await fetch(`${LB}/api/gateway/admin/dishes/upload`, {
  method: "POST", headers: { Cookie: admin.cookies, Origin: LB }, body: form });
check("Admin creates dish with image through ALB", upload.status === 200, `HTTP ${upload.status}`);
console.log(`UPLOAD_TAG=${tag}`);

await chefHub.stop(); await customerHub.stop();
const failed = results.filter(r => !r.ok).length;
console.log(`\n${results.length - failed}/${results.length} PASS`);
process.exit(failed ? 1 : 0);
