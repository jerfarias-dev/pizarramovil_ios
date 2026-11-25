// Aula Virtual — Servidor WS de referencia (HERRAMIENTA DEV del contrato asyncapi v0.4).
// NO es el backend de producción: es el banco de conformance para iOS/Android/web.
// Semántica espejo de ServerCore (móvil): lápiz validado por op, seq total, acks por lote,
// resume/diff, session.end/paused, grace de reconexión.
// Uso: node ref-server.js [puerto]   → ws://localhost:9001/v1/ws/sessions/{sid}?u={userId}
import { WebSocketServer } from "ws";
import { readFileSync } from "fs";
import { fileURLToPath } from "url";
import path from "path";

const PORT = Number(process.argv[2] || 9001);
const here = path.dirname(fileURLToPath(import.meta.url));
const FIXDIR = process.env.PIZARRA_FIXTURES || path.join(here, "../../fixtures");
const fixture = JSON.parse(readFileSync(path.join(FIXDIR, "classes.json"), "utf8"));
const FIXTURE_SCENE = JSON.parse(readFileSync(path.join(FIXDIR, "strokes_mat101.json"), "utf8"));
const grace = fixture.grace; // {pingTimeoutMs, reclaimPencilMs, rosterGraceMs, rejoinWindowMs, retentionMs, ladderMs}
let LEASE_MS = Number(process.env.PIZARRA_LEASE_MS || 60_000);

const sessions = new Map(); // sid -> state
function sessionState(sid) {
  if (!sessions.has(sid)) {
    // sid desconocido → sesión nueva con la SEMÁNTICA del fixture (lápiz del docente),
    // para que las suites corran con ids únicos sin estado compartido.
    const s = fixture.sessions.find(x => x.id === sid) || fixture.sessions[0];
    sessions.set(sid, {
      id: sid, classId: s.classId, status: s.status || "live",
      pencil: { holderId: s.pencil?.holderId ?? null, leaseExpiresAt: Date.now() + LEASE_MS, leaseEpoch: s.pencil?.leaseEpoch ?? 0 },
      seq: FIXTURE_SCENE.sceneBaseSeq,
      pages: structuredClone(FIXTURE_SCENE.pages), current: FIXTURE_SCENE.current,
      conns: new Map(),        // connId -> {ws, userId, unacked[], lastSeq, pendingRejoin}
      log: [],                 // [{seq, ev}]
      appliedIds: new Set(),
      openStrokes: new Map(),  // strokeId -> stroke obj (append O(1))
      openPage: new Map(),
      droppedAt: new Map(),    // userId -> ts
      leaseTimer: null,
    });
  }
  return sessions.get(sid);
}
const usersById = Object.fromEntries(fixture.users.map(u => [u.id, u]));
const isTeacher = uid => usersById[uid]?.role === "teacher";

function broadcastSess(sess, msg, exceptConn = null) {
  for (const [id, c] of sess.conns) if (id !== exceptConn && c.ws.readyState === 1) c.ws.send(JSON.stringify(msg));
}
function sendTo(sess, id, msg) { const c = sess.conns.get(id); if (c && c.ws.readyState === 1) c.ws.send(JSON.stringify(msg)); }

function scheduleLease(sess) {
  clearTimeout(sess.leaseTimer);
  const epoch = sess.pencil.leaseEpoch;
  sess.leaseTimer = setTimeout(() => {
    if (sess.pencil.leaseEpoch === epoch && sess.pencil.holderId) {
      sess.pencil = { holderId: null, leaseExpiresAt: null, leaseEpoch: epoch + 1 };
      broadcastSess(sess, { v: 1, ch: "control", type: "pencil.expired", sid: sess.id, ts: Date.now(), c: "server", d: { pencil: sess.pencil, note: "lease expirado" } });
    }
  }, LEASE_MS);
}
function pageOf(sess, index) {
  let p = sess.pages.find(x => x.index === index);
  if (!p) { p = { index, objects: [] }; sess.pages.push(p); }
  return p;
}

function applyDoc(sess, ev, author) {
  const d = ev.d || {};
  switch (ev.type) {
    case "stroke.begin": {
      const s = { type: "stroke", id: d.strokeId, authorId: author, tool: d.tool, color: d.color, width: d.width, points: [d.start] };
      sess.openStrokes.set(s.id, s); sess.openPage.set(s.id, d.page ?? sess.current);
      return { removed: null };
    }
    case "stroke.points": {
      const s = sess.openStrokes.get(d.strokeId);
      if (s) { s.points.push(...d.delta); if (d.interrupted) s.interrupted = true; }
      return { removed: null };
    }
    case "stroke.end": {
      const s = sess.openStrokes.get(d.strokeId);
      if (s) { sess.openStrokes.delete(d.strokeId); pageOf(sess, sess.openPage.get(d.strokeId) ?? sess.current).objects.push(s); }
      return { removed: null };
    }
    case "text.set": {
      const p = pageOf(sess, sess.current);
      const i = p.objects.findIndex(o => o.id === d.text.id);
      const obj = { type: "text", ...d.text };
      if (i >= 0) p.objects[i] = obj; else p.objects.push(obj);
      return { removed: null };
    }
    case "erase": {
      let removed = null;
      if (sess.openStrokes.has(d.objectId)) { removed = sess.openStrokes.get(d.objectId); sess.openStrokes.delete(d.objectId); }
      else for (const p of sess.pages) { const i = p.objects.findIndex(o => o.id === d.objectId); if (i >= 0) { removed = p.objects.splice(i, 1)[0]; break; } }
      return { removed };
    }
    case "page.add": sess.pages.push({ index: Math.max(0, ...sess.pages.map(p => p.index)) + 1, objects: [] }); return { removed: null };
    case "page.goto": if (sess.pages.some(p => p.index === d.index)) sess.current = d.index; return { removed: null };
    case "page.delete": if (sess.pages.length > 1) sess.pages = sess.pages.filter(p => p.index !== d.index); return { removed: null };
    default: return { removed: null };
  }
}
function inverseOf(ev) {
  const d = ev.d || {};
  if (ev.type === "stroke.begin") return { type: "erase", d: { objectId: d.strokeId } };
  if (ev.type === "text.set") return { type: "erase", d: { objectId: d.text.id } };
  if (ev.type === "erase") return null; // sin undo de borrado (documentado)
  return null;
}

/// Núcleo exportable: adjunta la semántica del pizarrón a un WebSocketServer existente.
/// opts: { authenticate?: (userId, token)=>bool, onEvent?: (kind, payload)=>void }
export function attachSessionHub(wss, opts = {}) {
if (opts.leaseMs) LEASE_MS = opts.leaseMs;
wss.on("connection", (ws, req) => {
  const url = new URL(req.url, "http://x");
  const sid = url.pathname.split("/").pop();
  const userId = url.searchParams.get("u") || "u-ana";
  if (opts.authenticate && !opts.authenticate(userId, url.searchParams.get("token"))) {
    ws.send(JSON.stringify({ v: 1, ch: "control", type: "error", sid, ts: Date.now(), c: "server",
                             d: { code: "AUTH_FAILED" } }));
    ws.close(4401, "auth failed"); return;
  }
  const sess = sessionState(sid);
  const connId = Math.random().toString(36).slice(2);

  sess.droppedAt.delete(userId);
  if (sess.status === "ended") { ws.send(JSON.stringify({ v: 1, ch: "control", type: "session.status", sid, ts: Date.now(), c: "server", d: { status: "ended" } })); ws.close(); return; }
  if (isTeacher(userId) && sess.status === "paused") { sess.status = "live"; broadcastSess(sess, { v: 1, ch: "control", type: "session.status", sid, ts: Date.now(), c: "server", d: { status: "live" } }); }

  sess.conns.set(connId, { ws, userId, unacked: [], lastSeq: 0 });

  // snapshot al entrar
  const snapPages = sess.pages.map(p => ({ ...p, objects: [...p.objects] }));
  sendTo(sess, connId, { v: 1, ch: "doc", type: "snapshot", sid, ts: Date.now(), c: "server", seq: ++sess.seq,
    d: { sceneBaseSeq: sess.seq, current: sess.current, pages: snapPages, pencil: sess.pencil } });
  sendTo(sess, connId, { v: 1, ch: "control", type: "pencil.state", sid, ts: Date.now(), c: "server", d: { pencil: sess.pencil } });
  if (sess.pencil.holderId) scheduleLease(sess);

  ws.on("message", (raw) => {
    let ev; try { ev = JSON.parse(raw.toString()); } catch { return; }
    const reply = (type, d, ch = ev.ch) => ({ v: 1, ch, type, sid, ts: Date.now(), c: userId, clientMsgId: ev.clientMsgId, seq: ch === "doc" ? sess.seq : undefined, d });

    if (ev.ch === "doc") {
      if (ev.type === "undo") {
        // undo: buscamos la última op aplicada por este usuario y reenviamos su inverso
        for (let i = sess.log.length - 1; i >= 0; i--) {
          const e = sess.log[i];
          if (e.author === userId && e.inverse) {
            const inv = { ...e.inverse, clientMsgId: `inv-${e.ev.clientMsgId}` };
            applyDoc(sess, { type: inv.type, d: inv.d }, userId);
            sess.seq = e.seq; // reusar orden: broadcast como op nueva
            const out = { v: 1, ch: "doc", type: inv.type, sid, ts: Date.now(), c: userId, seq: ++sess.seq, d: inv.d };
            sess.log.push({ seq: out.seq, ev: out, inverse: null, author: userId });
            broadcastSess(sess, out);
            sendTo(sess, connId, reply("ack", { ackedSeq: out.seq, ackedClientMsgIds: [ev.clientMsgId] }));
            return;
          }
        }
        sendTo(sess, connId, reply("op.rejected", { code: "NOTHING_TO_UNDO", targetClientMsgId: ev.clientMsgId }));
        return;
      }
      const needsPencil = ["stroke.begin", "stroke.points", "stroke.end", "text.set", "erase"].includes(ev.type);
      if (needsPencil && sess.pencil.holderId !== userId) {
        sendTo(sess, connId, reply("op.rejected", { code: "NOT_PENCIL_HOLDER", targetClientMsgId: ev.clientMsgId }, "doc"));
        return;
      }
      if (ev.clientMsgId && sess.appliedIds.has(ev.clientMsgId)) { // idempotencia
        sendTo(sess, connId, reply("ack", { ackedSeq: sess.seq, ackedClientMsgIds: [ev.clientMsgId] }));
        return;
      }
      sess.appliedIds.add(ev.clientMsgId);
      applyDoc(sess, ev, userId);
      const out = { v: 1, ch: "doc", type: ev.type, sid, ts: Date.now(), c: userId, seq: ++sess.seq, d: ev.d };
      sess.log.push({ seq: out.seq, ev: out, inverse: inverseOf(ev), author: userId });
      if (sess.log.length > 600) sess.log.splice(0, sess.log.length - 600);
      broadcastSess(sess, out);
      const conn = sess.conns.get(connId);
      conn.unacked.push(ev.clientMsgId); conn.lastSeq = out.seq;
      if (conn.unacked.length >= 5 || ev.type === "stroke.end") {
        sendTo(sess, connId, reply("ack", { ackedSeq: out.seq, ackedClientMsgIds: conn.unacked }));
        conn.unacked = [];
      }
      if (sess.pencil.holderId === userId) scheduleLease(sess);
    }
    else if (ev.ch === "control") {
      if (ev.type === "session.resume") {
        const last = ev.d?.lastAckedSeq ?? 0;
        const missed = sess.log.filter(e => e.seq > last).map(e => e.ev);
        for (const m of missed) sendTo(sess, connId, m);
        sendTo(sess, connId, reply("session.resumed", { mode: missed.length ? "diff" : "empty", baseSeq: sess.seq }));
        return;
      }
      if (ev.type === "pencil.take") {
        if (!sess.pencil.holderId) {
          sess.pencil = { holderId: userId, leaseExpiresAt: Date.now() + LEASE_MS, leaseEpoch: sess.pencil.leaseEpoch + 1 };
          broadcastSess(sess, { v: 1, ch: "control", type: "pencil.granted", sid, ts: Date.now(), c: "server", d: { pencil: sess.pencil } });
          scheduleLease(sess);
        } else {
          sendTo(sess, connId, { v: 1, ch: "control", type: "pencil.denied", sid, ts: Date.now(), c: "server", d: { pencil: sess.pencil, note: "ocupado" } });
        }
      } else if (ev.type === "pencil.release" && sess.pencil.holderId === userId) {
        sess.pencil = { holderId: null, leaseExpiresAt: null, leaseEpoch: sess.pencil.leaseEpoch + 1 };
        broadcastSess(sess, { v: 1, ch: "control", type: "pencil.released", sid, ts: Date.now(), c: "server", d: { pencil: sess.pencil } });
      } else if (ev.type === "pencil.grant" && isTeacher(userId)) {
        sess.pencil = { holderId: ev.d.targetUserId, leaseExpiresAt: Date.now() + LEASE_MS, leaseEpoch: sess.pencil.leaseEpoch + 1 };
        broadcastSess(sess, { v: 1, ch: "control", type: "pencil.granted", sid, ts: Date.now(), c: "server", d: { pencil: sess.pencil, note: "cedido" } });
        scheduleLease(sess);
      } else if (ev.type === "pencil.revoke" && isTeacher(userId) && sess.pencil.holderId === ev.d.targetUserId) {
        sess.pencil = { holderId: null, leaseExpiresAt: null, leaseEpoch: sess.pencil.leaseEpoch + 1 };
        broadcastSess(sess, { v: 1, ch: "control", type: "pencil.released", sid, ts: Date.now(), c: "server", d: { pencil: sess.pencil, note: "retirado" } });
      } else if (ev.type === "session.end" && isTeacher(userId)) {
        sess.status = "ended";
        opts.onEvent?.("session.end", { sid, scene: exportScene(sess) });
        broadcastSess(sess, { v: 1, ch: "control", type: "session.status", sid, ts: Date.now(), c: "server", d: { status: "ended" } });
      }
    }
    else if (ev.ch === "ephemeral") {
      broadcastSess(sess, { v: 1, ch: "ephemeral", type: ev.type, sid, ts: Date.now(), c: userId, d: ev.d }, connId === null ? null : undefined);
    }
  });

  ws.on("close", () => {
    opts.onEvent?.("scene.dirty", { sid });
    const c = sess.conns.get(connId); if (!c) return;
    sess.conns.delete(connId);
    sess.droppedAt.set(c.userId, Date.now());
    broadcastSess(sess, { v: 1, ch: "ephemeral", type: "presence.reconnecting", sid, ts: Date.now(), c: "server", d: { userId: c.userId, sinceMs: Date.now() } });
    if (sess.pencil.holderId === c.userId) {
      setTimeout(() => {
        if (sess.pencil.holderId === c.userId) {
          sess.pencil = { holderId: null, leaseExpiresAt: null, leaseEpoch: sess.pencil.leaseEpoch + 1 };
          broadcastSess(sess, { v: 1, ch: "control", type: "pencil.expired", sid, ts: Date.now(), c: "server", d: { pencil: sess.pencil, note: "reclaim" } });
        }
      }, grace.reclaimPencilMs);
    }
    if (isTeacher(c.userId) && sess.status === "live") {
      setTimeout(() => {
        const since = sess.droppedAt.get(c.userId);
        if (since && Date.now() - since < grace.rosterGraceMs + 5000 && sess.status === "live") {
          sess.status = "paused";
          broadcastSess(sess, { v: 1, ch: "control", type: "session.status", sid, ts: Date.now(), c: "server", d: { status: "paused" } });
        }
      }, grace.rosterGraceMs);
    }
  });
});

}  // fin attachSessionHub

/// Lee la escena actual de una sesión viva (para persistencia del backend).
export function peekSceneBySid(sid) {
  const sess = sessions.get(sid);
  return sess ? exportScene(sess) : null;
}

/// Snapshot serializable de la escena (para persistencia del backend).
export function exportScene(sess) {
  return { sceneBaseSeq: sess.seq, current: sess.current, pages: sess.pages, pencil: sess.pencil };
}

/// Crea un WebSocketServer standalone (uso del CLI ref-server).
export function standalone(port = PORT, opts = {}) {
  const wss = new WebSocketServer({ port });
  attachSessionHub(wss, opts);
  console.log(`[ref-server] ws://localhost:${port}/v1/ws/sessions/{sid}?u={userId}`);
  return wss;
}

if (import.meta.url === `file://${process.argv[1]}`) standalone(PORT);
