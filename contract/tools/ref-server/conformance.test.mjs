// Conformance del ref-server: ejercicio CANONICO del wire protocol v0.4.
// Los clientes móviles (WebSocketChannel) deben poder pasar esta misma secuencia.
import WebSocket from "ws";
const SID = process.env.REF_SID || ("ses-conf-" + Date.now());
const BASE = process.env.REF_URL || "ws://localhost:9001";
const url = u => `${BASE}/v1/ws/sessions/${SID}?u=${u}`;
let fails = 0;
const ok = (c, m) => { console.log((c ? "  ✓ " : "  ✗ ") + m); if (!c) fails++; };
class Box {                       // mailbox con historial: mata la carrera listener-vs-mensaje
  constructor(ws) { this.ws = ws; this.msgs = []; this.waiters = [];
    ws.on("message", raw => { const m = JSON.parse(raw); this.msgs.push(m);
      this.waiters = this.waiters.filter(w => { if (w.pred(m)) { w.res(m); return false; } return true; }); }); }
  send(ch, type, d, clientMsgId) { this.ws.send(JSON.stringify({ v: 1, ch, type, sid: SID, ts: Date.now(), c: this.userId, clientMsgId, d })); }
  async next(pred, ms = 3000) {
    const found = this.msgs.find(pred); if (found) return found;
    return await new Promise((res, rej) => {
      const t = setTimeout(() => rej(new Error("timeout")), ms);
      this.waiters.push({ pred, res: m => { clearTimeout(t); res(m); } }); }); }
}
const open = async (u) => { const w = new WebSocket(url(u)); await new Promise(r => w.on("open", r)); const b = new Box(w); b.userId = u; return b; };
const send = (w, ch, type, d, clientMsgId) =>
  w.send(JSON.stringify({ v: 1, ch, type, sid: SID, ts: Date.now(), c: "test", clientMsgId, d }));

console.log("== conformance ref-server ==");
const carlos = await open("u-carlos");
ok(await carlos.next(m => m.type === "snapshot").then(() => true), "snapshot al entrar");
ok(await carlos.next(m => m.type === "pencil.state").then(p => p.d.pencil.holderId === "u-carlos"),
   "fixture: lápiz del docente");

const ana = await open("u-ana");
await ana.next(m => m.type === "snapshot");
ana.send("doc", "stroke.begin", { strokeId: "x1", tool: "pen", color: "#FF000000", width: 6, page: 1, start: [10, 10] }, "a1");
ok(await ana.next(m => m.type === "op.rejected" && m.d.code === "NOT_PENCIL_HOLDER").then(() => true),
   "op sin lápiz → NOT_PENCIL_HOLDER");

carlos.send("control", "pencil.release", { userId: "u-carlos" }, "r1");
await carlos.next(m => m.type === "pencil.released");
ana.send("control", "pencil.take", { userId: "u-ana" }, "t1");
ok(await ana.next(m => m.type === "pencil.granted").then(m => m.d.pencil.holderId === "u-ana"),
   "ana toma lápiz tras release");

ana.send("doc", "stroke.begin", { strokeId: "x2", tool: "pen", color: "#FF6D28D9", width: 6, page: 1, start: [20, 20] }, "a2");
const b = await ana.next(m => m.type === "stroke.begin" && m.d?.strokeId === "x2");
ok(typeof b.seq === "number", `echo con seq=${b.seq}`);
ana.send("doc", "stroke.points", { strokeId: "x2", delta: [[25, 25], [30, 30]], interrupted: false }, "a3");
ana.send("doc", "stroke.end", { strokeId: "x2" }, "a4");
const ack = await ana.next(m => m.type === "ack" && m.d.ackedClientMsgIds.includes("a4"));
ok(ack.d.ackedSeq >= b.seq, "ack por lote confirma clientMsgIds");

ana.ws.close();
ok(await carlos.next(m => m.type === "pencil.expired" && m.d.note === "reclaim", 25000).then(() => true),
   "reclaim del lápiz tras desconexión (≤ grace)");

const ana2 = await open("u-ana");
await ana2.next(m => m.type === "snapshot");
ana2.send("control", "session.resume", { lastAckedSeq: 0 }, "rs1");
ok(await ana2.next(m => m.type === "session.resumed", 3000).then(() => true), "resume responde diff");

carlos.send("control", "session.end", { userId: "u-carlos" }, "e1");
ok(await carlos.next(m => m.type === "session.status" && m.d.status === "ended").then(() => true),
   "maestro finaliza → todos reciben ended");

const late = await open("u-bryan");
ok(await late.next(m => m.type === "session.status" && m.d.status === "ended", 3000).then(() => true),
   "join a sesión ended → rechazado");

carlos.ws.close(); late.ws.close();
console.log(fails ? `RESULTADO: ${fails} fallos` : "RESULTADO: CONFORMANCE OK ✓");
process.exit(fails ? 1 : 0);
